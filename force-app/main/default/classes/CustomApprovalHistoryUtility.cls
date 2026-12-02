/** ──────────────────────────────────────
 * @description Core service class for the custom approval process engine. Handles submission, step-by-step approval/rejection/recall flows,
 *              approver resolution (configured, dynamic, user-input), and post-action execution (field updates, email alerts, custom Apex).
 *              US-20095: each submission / approval runs in a savepoint, rolled back on any error (a validation rule or trigger error included) with the error shown to the user.
 *                  Submission guard: the process's Custom Permission (SubmitPermission__c) and entry criteria; "already pending" is checked by CustomApprovalTriggerHandler.
 *                  Process, step and action criteria are Boolean formulas on the record (FormulaEvaluatorService), read on the record as it is when each moment starts.
 *                  A step whose criteria are met but whose approvers resolve to nobody is skipped, like the standard "go to next step".
 *                  Order of a step approval: the step's StepApproval actions, then the next step is chosen on the updated record, its StepEntry actions run, then the emails.
 *                  Field updates are typed (Utils.convertFieldValue) and bypass the approval lock (CustomApprovalLockUtility).
 *                  Email actions send a Custom Email Alert (EmailService) with the approval roles of the action added as recipients and the tokens {ApprovalComments}, {ApprovalStep}, {ApprovalActor}, {ApprovalRecordLink};
 *                  they are queued and sent once all the DML succeeded, so a rolled-back approval never sends anything.
 * @author Charles EID
 * @testClass CustomApprovalHistoryUtilityTest
 * @coverage 90%   [01-12-26]
 * @lastModifiedBy Charles EID   [01-12-26]
 ────────────────────────────────────── */
public without sharing class CustomApprovalHistoryUtility {

    public class ApprovalException extends Exception {}

    public static final String STATUS_PENDING  = 'Pending';
    public static final String STATUS_APPROVED = 'Approved';
    public static final String STATUS_REJECTED = 'Rejected';
    public static final String STATUS_RECALLED = 'Recalled';

    public static final String TOKEN_COMMENTS = '{ApprovalComments}';
    public static final String TOKEN_STEP     = '{ApprovalStep}';
    public static final String TOKEN_ACTOR    = '{ApprovalActor}';
    public static final String TOKEN_LINK     = '{ApprovalRecordLink}';

    private static final String INITIAL_SUBMISSION = 'InitialSubmission';
    private static final String STEP_ENTRY         = 'StepEntry';
    private static final String STEP_APPROVAL      = 'StepApproval';
    private static final String STEP_REJECTION     = 'StepRejection';
    private static final String FINAL_APPROVAL     = 'FinalApproval';
    private static final String FINAL_REJECTION    = 'FinalRejection';
    private static final String RECALL             = 'Recall';
    private static final Set<String> PROCESS_ACTION_TYPES = new Set<String>{ INITIAL_SUBMISSION, FINAL_APPROVAL, FINAL_REJECTION, RECALL };

    private static final String KIND_FIELD_UPDATE = 'FieldUpdate';
    private static final String KIND_EMAIL_ALERT  = 'EmailAlert';
    private static final String KIND_CUSTOM_APEX  = 'CustomApex';

    public static Set<Id> submittingRecordIds = new Set<Id>(); // Records whose submission actions are running (the standard's "Started" approval): SM034_AgreementService checks their required fields
    private static List<EmailService.EmailRequest> pendingEmails = new List<EmailService.EmailRequest>(); // Emails of the running submission or approval, sent by sendPendingEmails once all its DML succeeded
    @TestVisible
    private static ProcessDefinition testProcess; // In-memory process used instead of the deployed records of the same DeveloperName (tests: the deployed records can change in any org)
    @TestVisible
    private static Map<String, List<ApprovalStepApproverConfig__mdt>> testApproversByStep; // In-memory approvers by step DeveloperName, used with testProcess
    @TestVisible
    private static Boolean buildEmailsOnly = false; // Tests: the emails are built (configuration checked) but not sent, the Developer Edition email quota being checked in tests too
    @TestVisible
    private static List<Messaging.SingleEmailMessage> builtEmails = new List<Messaging.SingleEmailMessage>(); // Tests (buildEmailsOnly): the messages built, to check their recipients and content
    @TestVisible
    private static List<EmailService.EmailRequest> builtEmailRequests = new List<EmailService.EmailRequest>(); // Tests (buildEmailsOnly): the request of each built message (same order), to know its Custom Email Alert
    private static Map<Id, Boolean> isAdministratorByUserId = new Map<Id, Boolean>(); // Read once per user per transaction: the lock asks on every update of a locked object

    // ─── submitForApproval ────────────────────────────────────────────────────────
    @AuraEnabled(cacheable=false)
    public static ProcessResult submitForApproval(Id recordId, String processName, String comments) {
        ProcessResult result = new ProcessResult();
        result.success      = false;
        result.errorMessage = null;
        Savepoint sp = Database.setSavepoint();
        try {
            ProcessDefinition process = loadProcess(processName);
            if (String.isNotBlank(process.config.SubmitPermission__c) && !FeatureManagement.checkPermission(process.config.SubmitPermission__c)) throw new ApprovalException(String.format(Label.CustomApproval_SubmitPermissionMissing, new List<String>{ process.config.MasterLabel }));

            RecordCriteria criteria = new RecordCriteria(recordId, process.getCriteriaTexts());
            if (!criteria.isMet(process.config.EntryCriteria__c)) throw new ApprovalException(String.format(Label.CustomApproval_EntryCriteriaNotMet, new List<String>{ process.config.MasterLabel }));

            NextStep firstStep = findNextStep(process.steps, criteria, recordId, null);
            if (firstStep == null) throw new ApprovalException('No step of the approval process "' + process.config.MasterLabel + '" applies to this record, or no approver could be resolved for it.');

            Id currentUserId = UserInfo.getUserId();
            String relatedToLabel = resolveRelatedToLabel(recordId, process.config.TargetLabelFieldApiName__c);
            CustomApproval__c approval = createCustomApproval(String.valueOf(recordId), processName, STATUS_PENDING, currentUserId, firstStep.step.DeveloperName, comments, false, relatedToLabel);
            insert approval;

            List<CustomApprovalStep__c> steps = new List<CustomApprovalStep__c>();
            steps.add(createCustomApprovalStep(approval.Id, 'Submitted', 'Submitted', 'Started', false, null, null, null, null, currentUserId, System.now(), comments, null));
            steps.addAll(buildStepRecords(approval.Id, firstStep.step, firstStep.assignments, currentUserId));
            insert steps;

            ActionContext context = new ActionContext(process, criteria, recordId, currentUserId, comments);
            context.enterStep(firstStep);
            submittingRecordIds.add(recordId);
            List<ApprovalActionConfig__mdt> submissionEmails = runActions(context, null, INITIAL_SUBMISSION);
            List<ApprovalActionConfig__mdt> entryEmails = runActions(context, firstStep.step.DeveloperName, STEP_ENTRY);
            submittingRecordIds.remove(recordId);
            queueEmails(submissionEmails, context);
            queueEmails(entryEmails, context);
            sendPendingEmails();
            result.success = true;
        }
        catch (Exception ex) {
            Database.rollback(sp);
            pendingEmails.clear();
            submittingRecordIds.remove(recordId);
            result.errorMessage = getErrorMessage(ex);
        }
        return result;
    }

    // ─── processApproval ─────────────────────────────────────────────────────────
    @AuraEnabled(cacheable=false)
    public static ProcessResult processApproval(Id stepId, String action, String comments, List<Id> userInputApproverIds) {
        ProcessResult result = new ProcessResult();
        result.success      = false;
        result.errorMessage = null;
        Savepoint sp = Database.setSavepoint();
        try {
            CustomApprovalStep__c currentStep = [SELECT Id, CustomApproval__c, StepDeveloperName__c, StepLabel__c, AssignedTo__c, IsCurrentStep__c,
                                                    CustomApproval__r.ProcessDeveloperName__c,
                                                    CustomApproval__r.TargetRecordId__c,
                                                    CustomApproval__r.SubmittedBy__c,
                                                    CustomApproval__r.Status__c
                                                 FROM CustomApprovalStep__c
                                                 WHERE Id = :stepId LIMIT 1];
            if (currentStep.CustomApproval__r.Status__c != STATUS_PENDING || !currentStep.IsCurrentStep__c) throw new ApprovalException('This approval step has already been processed. Refresh the page.');

            ProcessDefinition process = loadProcess(currentStep.CustomApproval__r.ProcessDeveloperName__c);
            Id targetRecordId = (Id) currentStep.CustomApproval__r.TargetRecordId__c;
            RecordCriteria criteria = new RecordCriteria(targetRecordId, process.getCriteriaTexts());
            ActionContext context = new ActionContext(process, criteria, targetRecordId, currentStep.CustomApproval__r.SubmittedBy__c, comments);

            if (action == 'Removed') {
                handleRecall(currentStep, context);
            }
            else {
                currentStep.Status__c         = (action == 'Approve') ? STATUS_APPROVED : STATUS_REJECTED;
                currentStep.IsCurrentStep__c  = false;
                currentStep.ActualApprover__c = context.actorId;
                currentStep.ActionDate__c     = System.now();
                currentStep.Comments__c       = comments;
                update currentStep;

                List<CustomApprovalStep__c> siblings = [SELECT Id, AssignedTo__c
                                                        FROM CustomApprovalStep__c
                                                        WHERE CustomApproval__c = :currentStep.CustomApproval__c
                                                          AND StepDeveloperName__c = :currentStep.StepDeveloperName__c
                                                          AND IsCurrentStep__c = true
                                                          AND Id != :stepId];
                context.currentApproverIds = collectAssigneeIds(currentStep, siblings);
                context.stepLabel          = currentStep.StepLabel__c;

                if (action == 'Reject') {
                    handleReject(currentStep, siblings, context);
                }
                else {
                    handleApprove(currentStep, siblings, context, userInputApproverIds);
                }
            }
            sendPendingEmails();
            result.success = true;
        }
        catch (Exception ex) {
            Database.rollback(sp);
            pendingEmails.clear();
            result.errorMessage = getErrorMessage(ex);
        }
        return result;
    }

    // ─── Shared permission helpers (used by history + inbox controllers and the lock) ─────────
    public static Boolean isAdministrator(Id userId) {
        if (isAdministratorByUserId.containsKey(userId)) return isAdministratorByUserId.get(userId);
        List<PermissionSetAssignment> adminProfiles = [SELECT Id
                                                       FROM PermissionSetAssignment
                                                       WHERE AssigneeId = :userId
                                                         AND PermissionSet.IsOwnedByProfile = true
                                                         AND PermissionSet.Profile.Name LIKE '%Administrator%' LIMIT 1];
        isAdministratorByUserId.put(userId, !adminProfiles.isEmpty());
        return isAdministratorByUserId.get(userId);
    }

    public static Map<String, Boolean> buildStepConfigMap(Set<String> processDevNames) {
        Map<String, Boolean> result = new Map<String, Boolean>();
        for (ApprovalStepApproverConfig__mdt cfg : [SELECT StepConfig__r.DeveloperName, ApproverSource__c
                                                    FROM ApprovalStepApproverConfig__mdt
                                                    WHERE StepConfig__r.ProcessConfig__r.DeveloperName IN :processDevNames]) {
            if (cfg.ApproverSource__c == 'UserInput') {
                result.put(cfg.StepConfig__r.DeveloperName, true);
            }
        }
        return result;
    }

    // Users who can act on the pending step of each record (assigned directly or through a queue, its public groups and roles), by record: the CurrentApprovers exemption of the approval lock
    public static Map<Id, Set<Id>> getCurrentApproverIds(Set<Id> targetIds) {
        Map<Id, Set<Id>> result = new Map<Id, Set<Id>>();
        Set<String> targetIdTexts = new Set<String>();
        for (Id targetId : targetIds) targetIdTexts.add(String.valueOf(targetId));

        List<CustomApprovalStep__c> pendingSteps = [SELECT AssignedTo__c, CustomApproval__r.TargetRecordId__c
                                                    FROM CustomApprovalStep__c
                                                    WHERE IsCurrentStep__c = true
                                                      AND CustomApproval__r.Status__c = :STATUS_PENDING
                                                      AND CustomApproval__r.TargetRecordId__c IN :targetIdTexts];
        Set<Id> assignedIds = new Set<Id>();
        for (CustomApprovalStep__c step : pendingSteps) {
            if (String.isNotBlank(step.AssignedTo__c)) assignedIds.add((Id) step.AssignedTo__c);
        }
        Map<Id, List<Id>> membersByAssignee = QueueMemberService.resolveMembers(assignedIds);
        for (CustomApprovalStep__c step : pendingSteps) {
            if (String.isBlank(step.AssignedTo__c)) continue;
            Id targetId = (Id) step.CustomApproval__r.TargetRecordId__c;
            if (!result.containsKey(targetId)) result.put(targetId, new Set<Id>());
            result.get(targetId).addAll(membersByAssignee.get((Id) step.AssignedTo__c) ?? new List<Id>());
        }
        return result;
    }

    // ─── Record factories ─────────────────────────────────────────────────────────
    public static CustomApproval__c createCustomApproval(String targetRecordId, String processDevName, String status, Id submittedById, String currentStepDevName, String comments, Boolean readOnly, String relatedToLabel) {
        return new CustomApproval__c(
            TargetRecordId__c       = targetRecordId,
            Status__c               = status,
            SubmittedBy__c          = submittedById,
            ProcessDeveloperName__c = processDevName,
            CurrentStepDevName__c   = currentStepDevName,
            Comments__c             = comments,
            TECH_ReadOnly__c        = readOnly,
            RelatedToLabel__c       = relatedToLabel
        );
    }

    public static CustomApprovalStep__c createCustomApprovalStep(Id approvalId, String stepDevName, String stepLabel, String status, Boolean isCurrentStep, String assignedToId, String assignedToName, String origAssignedToId, String origAssignedToName, Id actualApproverId, Datetime actionDate, String comments, Id previousApproverId) {
        return new CustomApprovalStep__c(
            CustomApproval__c         = approvalId,
            StepDeveloperName__c      = stepDevName,
            StepLabel__c              = stepLabel,
            Status__c                 = status,
            IsCurrentStep__c          = isCurrentStep,
            AssignedTo__c             = assignedToId,
            AssignedToName__c         = assignedToName,
            OriginalAssignedTo__c     = origAssignedToId,
            OriginalAssignedToName__c = origAssignedToName,
            ActualApprover__c         = actualApproverId,
            ActionDate__c             = actionDate,
            Comments__c               = comments,
            PreviousApprover__c       = previousApproverId
        );
    }

    // ─── processApproval handlers ─────────────────────────────────────────────────
    private static void handleRecall(CustomApprovalStep__c currentStep, ActionContext context) {
        List<CustomApprovalStep__c> pendingSteps = [SELECT Id, AssignedTo__c
                                                    FROM CustomApprovalStep__c
                                                    WHERE CustomApproval__c = :currentStep.CustomApproval__c
                                                      AND IsCurrentStep__c = true];
        for (CustomApprovalStep__c s : pendingSteps) {
            if (String.isNotBlank(s.AssignedTo__c)) context.currentApproverIds.add((Id) s.AssignedTo__c);
        }
        context.stepLabel = currentStep.StepLabel__c;
        recallSteps(pendingSteps, context.actorId, context.comments);
        closeApproval(currentStep.CustomApproval__c, STATUS_RECALLED);
        queueEmails(runActions(context, null, RECALL), context);
    }

    private static void handleReject(CustomApprovalStep__c currentStep, List<CustomApprovalStep__c> siblings, ActionContext context) {
        recallSteps(siblings, context.actorId, null);
        closeApproval(currentStep.CustomApproval__c, STATUS_REJECTED);
        List<ApprovalActionConfig__mdt> rejectionEmails = runActions(context, currentStep.StepDeveloperName__c, STEP_REJECTION);
        List<ApprovalActionConfig__mdt> finalEmails = runActions(context, null, FINAL_REJECTION);
        queueEmails(rejectionEmails, context);
        queueEmails(finalEmails, context);
    }

    // StepApproval actions first, then the next step is chosen on the updated record (a field they update can route it), then its StepEntry actions, then the emails
    private static void handleApprove(CustomApprovalStep__c currentStep, List<CustomApprovalStep__c> siblings, ActionContext context, List<Id> userInputApproverIds) {
        ApprovalStepConfig__mdt stepConfig = context.process.getStep(currentStep.StepDeveloperName__c);
        if (stepConfig.ApprovalMode__c == 'All' && !siblings.isEmpty()) return;
        if (stepConfig.ApprovalMode__c == 'Any' && !siblings.isEmpty()) recallSteps(siblings, context.actorId, null);

        List<ApprovalActionConfig__mdt> approvalEmails = runActions(context, stepConfig.DeveloperName, STEP_APPROVAL);
        NextStep next = findNextStep(context.process.getStepsAfter(stepConfig.StepOrder__c), context.criteria, context.targetRecordId, userInputApproverIds);
        if (next != null) {
            insert buildStepRecords(currentStep.CustomApproval__c, next.step, next.assignments, context.actorId);
            context.nextApproverIds = next.getApproverIds();
            ActionContext entryContext = context.cloneContext();
            entryContext.enterStep(next);
            List<ApprovalActionConfig__mdt> entryEmails = runActions(entryContext, next.step.DeveloperName, STEP_ENTRY);
            update new CustomApproval__c(Id = currentStep.CustomApproval__c, CurrentStepDevName__c = next.step.DeveloperName);
            queueEmails(approvalEmails, context);
            queueEmails(entryEmails, entryContext);
        }
        else {
            closeApproval(currentStep.CustomApproval__c, STATUS_APPROVED);
            List<ApprovalActionConfig__mdt> finalEmails = runActions(context, null, FINAL_APPROVAL);
            queueEmails(approvalEmails, context);
            queueEmails(finalEmails, context);
        }
    }

    // ─── Shared step helpers ──────────────────────────────────────────────────────
    private static void recallSteps(List<CustomApprovalStep__c> steps, Id actorId, String comments) {
        for (CustomApprovalStep__c s : steps) {
            s.Status__c         = STATUS_RECALLED;
            s.IsCurrentStep__c  = false;
            s.ActualApprover__c = actorId;
            s.ActionDate__c     = System.now();
            if (comments != null) s.Comments__c = comments;
        }
        if (!steps.isEmpty()) update steps;
    }

    private static void closeApproval(Id approvalId, String status) {
        update new CustomApproval__c(Id = approvalId, Status__c = status, CurrentStepDevName__c = null);
    }

    private static List<CustomApprovalStep__c> buildStepRecords(Id approvalId, ApprovalStepConfig__mdt step, List<ApproverAssignment> assignments, Id previousApproverId) {
        List<CustomApprovalStep__c> records = new List<CustomApprovalStep__c>();
        for (ApproverAssignment a : assignments) {
            records.add(createCustomApprovalStep(approvalId, step.DeveloperName, step.StepLabel__c, STATUS_PENDING, true, String.valueOf(a.approverId), a.approverName, String.valueOf(a.approverId), a.approverName, null, null, null, previousApproverId));
        }
        return records;
    }

    private static Set<Id> collectAssigneeIds(CustomApprovalStep__c currentStep, List<CustomApprovalStep__c> siblings) {
        Set<Id> ids = new Set<Id>();
        if (String.isNotBlank(currentStep.AssignedTo__c)) ids.add((Id) currentStep.AssignedTo__c);
        for (CustomApprovalStep__c s : siblings) {
            if (String.isNotBlank(s.AssignedTo__c)) ids.add((Id) s.AssignedTo__c);
        }
        return ids;
    }

    private static ProcessDefinition loadProcess(String processName) {
        if (testProcess != null && testProcess.config.DeveloperName == processName) return testProcess;
        return new ProcessDefinition(processName);
    }

    // DML errors (validation rules, trigger addError) show their own message, without the "FIELD_CUSTOM_VALIDATION_EXCEPTION" prefix
    private static String getErrorMessage(Exception ex) {
        return ex instanceof DmlException ? ((DmlException) ex).getDmlMessage(0) : ex.getMessage();
    }

    // ─── Step selection ───────────────────────────────────────────────────────────
    // First step of the ordered list whose criteria are met and whose approvers resolve to someone (a step with nobody to approve is skipped, like the standard "go to next step"); null when none
    private static NextStep findNextStep(List<ApprovalStepConfig__mdt> orderedSteps, RecordCriteria criteria, Id recordId, List<Id> userInputIds) {
        for (ApprovalStepConfig__mdt step : orderedSteps) {
            if (!criteria.isMet(step.EntryCriteria__c)) continue;
            List<ApproverAssignment> assignments = resolveApprovers(step, recordId, userInputIds);
            if (!assignments.isEmpty()) return new NextStep(step, assignments);
        }
        return null;
    }

    // ─── resolveApprovers ────────────────────────────────────────────────────────
    private static List<ApproverAssignment> resolveApprovers(ApprovalStepConfig__mdt step, Id targetObjectId, List<Id> userInputIds) {
        List<ApproverAssignment> result = new List<ApproverAssignment>();
        List<ApprovalStepApproverConfig__mdt> approverConfigs;
        if (testApproversByStep != null) {
            approverConfigs = testApproversByStep.get(step.DeveloperName) ?? new List<ApprovalStepApproverConfig__mdt>();
        }
        else {
            approverConfigs = [SELECT ApproverSource__c, ApproverType__c, ApproverValue__c, ApproverResolverClass__c, ExecutionOrder__c
                               FROM ApprovalStepApproverConfig__mdt
                               WHERE StepConfig__r.DeveloperName = :step.DeveloperName
                               ORDER BY ExecutionOrder__c ASC];
        }
        for (ApprovalStepApproverConfig__mdt cfg : approverConfigs) {
            if (cfg.ApproverSource__c == 'Configured') {
                result.addAll(resolveConfiguredApprover(cfg, targetObjectId));
            }
            else if (cfg.ApproverSource__c == 'Dynamic') {
                result.addAll(resolveDynamicApprovers(cfg, targetObjectId));
            }
            else if (cfg.ApproverSource__c == 'UserInput') {
                result.addAll(resolveUserInputApprovers(userInputIds));
            }
        }
        return result;
    }

    private static List<ApproverAssignment> resolveConfiguredApprover(ApprovalStepApproverConfig__mdt cfg, Id targetObjectId) {
        ApproverAssignment assignment;
        if (cfg.ApproverType__c == 'User') assignment = resolveConfiguredUser(cfg.ApproverValue__c);
        if (cfg.ApproverType__c == 'Queue') assignment = resolveConfiguredQueue(cfg.ApproverValue__c);
        if (cfg.ApproverType__c == 'RelatedUser') assignment = resolveRelatedUser(cfg.ApproverValue__c, targetObjectId);
        return assignment != null ? new List<ApproverAssignment>{ assignment } : new List<ApproverAssignment>();
    }

    private static ApproverAssignment resolveConfiguredUser(String username) {
        List<User> users = [SELECT Id, Name FROM User WHERE Username = :username LIMIT 1];
        return users.isEmpty() ? null : new ApproverAssignment(users[0].Id, users[0].Name);
    }

    private static ApproverAssignment resolveConfiguredQueue(String devName) {
        List<Group> queues = [SELECT Id, Name FROM Group WHERE DeveloperName = :devName AND Type = 'Queue' LIMIT 1];
        return queues.isEmpty() ? null : new ApproverAssignment(queues[0].Id, queues[0].Name);
    }

    private static ApproverAssignment resolveRelatedUser(String fieldApiName, Id targetObjectId) {
        try {
            String objectName = targetObjectId.getSObjectType().getDescribe().getName();
            SObject record = Database.query('SELECT ' + fieldApiName + ' FROM ' + objectName + ' WHERE Id = :targetObjectId LIMIT 1');
            Id relatedUserId = (Id) record.get(fieldApiName);
            if (relatedUserId == null) return null;
            List<User> users = [SELECT Id, Name FROM User WHERE Id = :relatedUserId LIMIT 1];
            return users.isEmpty() ? null : new ApproverAssignment(users[0].Id, users[0].Name);
        }
        catch (Exception e) {
            System.debug('resolveRelatedUser error: ' + e.getMessage());
            return null;
        }
    }

    private static List<ApproverAssignment> resolveDynamicApprovers(ApprovalStepApproverConfig__mdt cfg, Id targetObjectId) {
        List<ApproverAssignment> result = new List<ApproverAssignment>();
        if (String.isBlank(cfg.ApproverResolverClass__c)) return result;
        try {
            IApproverResolver resolver = (IApproverResolver) Type.forName(cfg.ApproverResolverClass__c).newInstance();
            for (Id resolvedId : resolver.resolve(targetObjectId)) {
                result.add(new ApproverAssignment(resolvedId, resolveApproverName(resolvedId)));
            }
        }
        catch (Exception e) {
            System.debug('resolveDynamicApprovers error: ' + e.getMessage());
        }
        return result;
    }

    private static List<ApproverAssignment> resolveUserInputApprovers(List<Id> userInputIds) {
        List<ApproverAssignment> result = new List<ApproverAssignment>();
        if (userInputIds == null || userInputIds.isEmpty()) return result;
        for (User u : [SELECT Id, Name FROM User WHERE Id IN :userInputIds]) {
            result.add(new ApproverAssignment(u.Id, u.Name));
        }
        return result;
    }

    private static String resolveApproverName(Id approverId) {
        String prefix = String.valueOf(approverId).left(3);
        if (prefix == '005') {
            List<User> users = [SELECT Name FROM User WHERE Id = :approverId LIMIT 1];
            return users.isEmpty() ? String.valueOf(approverId) : users[0].Name;
        }
        if (prefix == '00G') {
            List<Group> groups = [SELECT Name FROM Group WHERE Id = :approverId LIMIT 1];
            return groups.isEmpty() ? String.valueOf(approverId) : groups[0].Name;
        }
        return String.valueOf(approverId);
    }

    // ─── Actions ──────────────────────────────────────────────────────────────────
    // Runs the field updates and Apex actions of one moment (every criteria read on the record as it was when the moment started) and returns its email actions, queued by the caller once the approvers of the moment are known
    private static List<ApprovalActionConfig__mdt> runActions(ActionContext context, String stepDevName, String actionType) {
        List<ApprovalActionConfig__mdt> emailActions = new List<ApprovalActionConfig__mdt>();
        List<ApprovalActionConfig__mdt> recordActions = new List<ApprovalActionConfig__mdt>();
        for (ApprovalActionConfig__mdt action : context.process.getActions(stepDevName, actionType)) {
            if (!context.criteria.isMet(action.EntryCriteria__c)) continue;
            if (action.ActionKind__c == KIND_EMAIL_ALERT) {
                emailActions.add(action);
            }
            else {
                recordActions.add(action);
            }
        }
        if (recordActions.isEmpty()) return emailActions;

        // The field updates of a moment are saved together, one DML per record (each DML runs the record's whole trigger chain); an Apex action first saves the updates before it, keeping the configured order
        Map<Id, SObject> updatesById = new Map<Id, SObject>();
        CustomApprovalLockUtility.bypass = true;
        try {
            for (ApprovalActionConfig__mdt action : recordActions) {
                if (action.ActionKind__c == KIND_FIELD_UPDATE) addFieldUpdate(action, context.targetRecordId, updatesById);
                if (action.ActionKind__c == KIND_CUSTOM_APEX) {
                    saveFieldUpdates(updatesById);
                    executeCustomApex(action, context);
                }
            }
            saveFieldUpdates(updatesById);
        }
        finally {
            CustomApprovalLockUtility.bypass = false;
        }
        context.criteria.refresh();
        return emailActions;
    }

    private static void saveFieldUpdates(Map<Id, SObject> updatesById) {
        if (updatesById.isEmpty()) return;
        update updatesById.values();
        updatesById.clear();
    }

    // TargetFieldApiName__c is a field of the record or a lookup path to a parent's field (Agreement__r.Status__c); the value is converted to the field's type and added to that record's pending update
    private static void addFieldUpdate(ApprovalActionConfig__mdt action, Id targetRecordId, Map<Id, SObject> updatesById) {
        List<String> parts = action.TargetFieldApiName__c.trim().split('\\.');
        String finalField = parts.remove(parts.size() - 1);

        Id updateRecordId = targetRecordId;
        if (!parts.isEmpty()) {
            String relationshipPath = String.join(parts, '.');
            String objectApiName = targetRecordId.getSObjectType().getDescribe().getName();
            SObject rec = Database.query('SELECT ' + relationshipPath + '.Id FROM ' + objectApiName + ' WHERE Id = :targetRecordId LIMIT 1');

            SObject parentRec = rec;
            for (String part : parts) {
                parentRec = parentRec.getSObject(part);
                if (parentRec == null) return;
            }
            updateRecordId = (Id) parentRec.get('Id');
        }

        Schema.SObjectType objectType = updateRecordId.getSObjectType();
        if (!updatesById.containsKey(updateRecordId)) updatesById.put(updateRecordId, objectType.newSObject(updateRecordId));
        updatesById.get(updateRecordId).put(finalField, Utils.convertFieldValue(objectType, finalField, action.FieldValue__c));
    }

    private static void executeCustomApex(ApprovalActionConfig__mdt action, ActionContext context) {
        if (String.isBlank(action.ActionClass__c)) return;
        IApprovalAction customAction = (IApprovalAction) Type.forName(action.ActionClass__c).newInstance();
        customAction.execute(context.targetRecordId, context.actorId, context.toMap());
    }

    // Each email action sends its Custom Email Alert (template + recipient rows), the approval roles checked on the action added in To; queued until sendPendingEmails
    private static void queueEmails(List<ApprovalActionConfig__mdt> emailActions, ActionContext context) {
        if (emailActions.isEmpty()) return;

        String objectApiName = String.valueOf(context.targetRecordId.getSObjectType());
        for (ApprovalActionConfig__mdt action : emailActions) {
            String alertName = action.CustomEmailAlert__r?.DeveloperName;
            if (String.isBlank(alertName)) throw new ApprovalException('The email action ' + action.DeveloperName + ' has no Custom Email Alert.');

            Set<String> roles = new Set<String>();
            if (action.NotifyCurrentStepApprovers__c) roles.add('CurrentStepApprovers');
            if (action.NotifyNextStepApprovers__c)    roles.add('NextStepApprovers');
            if (action.NotifySubmitter__c)            roles.add('Submitter');
            if (action.NotifyRecordOwner__c)          roles.add('RecordOwner');

            EmailService.EmailRequest request = new EmailService.EmailRequest(alertName, context.targetRecordId);
            request.to.userOrGroupIds.addAll(EmailService.resolveRecipientIds(roles, context.currentApproverIds, context.nextApproverIds, context.submittedById, context.targetRecordId, objectApiName));
            request.replacements.putAll(context.getTokens());
            pendingEmails.add(request);
        }
    }

    // Last statement of a submission or approval, after all its DML: one Messaging.sendEmail for every queued email, then the email logs are flushed (the engine is their entry point)
    private static void sendPendingEmails() {
        if (pendingEmails.isEmpty()) return;
        List<EmailService.EmailRequest> requests = new List<EmailService.EmailRequest>(pendingEmails);
        pendingEmails.clear();
        if (buildEmailsOnly) {
            List<EmailService.EmailRequest> requestByEmail = new List<EmailService.EmailRequest>();
            builtEmails.addAll(EmailService.build(requests, requestByEmail));
            builtEmailRequests.addAll(requestByEmail);
            return;
        }
        EmailService.send(requests);
        OperationLogService.flush();
    }

    // ─── Criteria: inputs of the formula fields ───────────────────────────────────
    // FormulaEval recalculates a formula field a criteria reads (e.g. GridRequested__c, FinalRisk__c) from its own inputs, which must be queried too: followed through lookups (prefix) and nested formula fields
    private static Set<String> getFormulaFieldInputs(Schema.SObjectType objectType, Set<String> paths, String prefix, Integer depth) {
        Set<String> inputs = new Set<String>();
        if (depth > FormulaEvaluatorService.MAX_RELATIONSHIP_HOPS) return inputs;

        Map<String, Schema.SObjectField> fieldsByName = objectType.getDescribe().fields.getMap();
        for (String path : paths) {
            if (path.contains('.')) {
                Schema.SObjectField lookup = FormulaEvaluatorService.getLookup(objectType, path.substringBefore('.'));
                if (lookup == null || lookup.getDescribe().getReferenceTo().size() != 1) continue;
                inputs.addAll(getFormulaFieldInputs(lookup.getDescribe().getReferenceTo()[0], new Set<String>{ path.substringAfter('.') }, prefix + path.substringBefore('.') + '.', depth + 1));
                continue;
            }
            Schema.DescribeFieldResult field = fieldsByName.get(path.toLowerCase())?.getDescribe();
            if (field == null || !field.isCalculated() || String.isBlank(field.getCalculatedFormula())) continue;

            Set<String> formulaInputs;
            try {
                FormulaEvaluatorService.Context formulaContext = new FormulaEvaluatorService.Context(objectType).withReturnType(getFormulaReturnType(field.getType()));
                formulaInputs = FormulaEvaluatorService.compile(formulaContext, field.getCalculatedFormula()).getQueryFields(null);
            }
            catch (Exception e) {
                continue; // a formula FormulaEval can't compile (e.g. HYPERLINK, IMAGE): its inputs stay unknown, as before
            }
            for (String input : formulaInputs) inputs.add(prefix + input);
            inputs.addAll(getFormulaFieldInputs(objectType, formulaInputs, prefix, depth + 1));
        }
        return inputs;
    }

    private static FormulaEval.FormulaReturnType getFormulaReturnType(Schema.DisplayType fieldType) {
        switch on fieldType {
            when BOOLEAN {
                return FormulaEval.FormulaReturnType.BOOLEAN;
            }
            when DATE {
                return FormulaEval.FormulaReturnType.DATE;
            }
            when DATETIME {
                return FormulaEval.FormulaReturnType.DATETIME;
            }
            when DOUBLE, CURRENCY, PERCENT, INTEGER, LONG {
                return FormulaEval.FormulaReturnType.DECIMAL;
            }
            when else {
                return FormulaEval.FormulaReturnType.STRING;
            }
        }
    }

    // ─── Label resolution ─────────────────────────────────────────────────────────
    private static String resolveRelatedToLabel(Id recordId, String fieldApiName) {
        if (recordId == null || String.isBlank(fieldApiName)) return null;
        try {
            String objType = recordId.getSObjectType().getDescribe().getName();
            SObject rec = Database.query('SELECT ' + fieldApiName + ' FROM ' + objType + ' WHERE Id = :recordId LIMIT 1');
            return (String) rec.get(fieldApiName);
        }
        catch (Exception e) {
            return null;
        }
    }

    // ─── Inner classes ────────────────────────────────────────────────────────────
    public class ProcessResult {
        @AuraEnabled public Boolean success;
        @AuraEnabled public String  errorMessage;
    }

    private class ApproverAssignment {
        public Id     approverId;
        public String approverName;
        ApproverAssignment(Id approverId, String approverName) {
            this.approverId   = approverId;
            this.approverName = approverName;
        }
    }

    // A step about to become the waiting step, with its approvers
    private class NextStep {
        public ApprovalStepConfig__mdt step;
        public List<ApproverAssignment> assignments;
        NextStep(ApprovalStepConfig__mdt step, List<ApproverAssignment> assignments) {
            this.step        = step;
            this.assignments = assignments;
        }

        public Set<Id> getApproverIds() {
            Set<Id> ids = new Set<Id>();
            for (ApproverAssignment a : assignments) ids.add(a.approverId);
            return ids;
        }
    }

    // Configuration of one process, read once per submission or approval: the process, its ordered steps and its active actions by step and action type
    @TestVisible
    private class ProcessDefinition {
        public ApprovalProcessConfig__mdt config;
        public List<ApprovalStepConfig__mdt> steps;
        private Map<String, List<ApprovalActionConfig__mdt>> actionsByKey = new Map<String, List<ApprovalActionConfig__mdt>>();

        // In-memory process (tests): steps in order, actions by step DeveloperName (blank key = process-level actions)
        public ProcessDefinition(ApprovalProcessConfig__mdt config, List<ApprovalStepConfig__mdt> steps, Map<String, List<ApprovalActionConfig__mdt>> actionsByStep) {
            this.config = config;
            this.steps  = steps;
            for (String stepDevName : actionsByStep.keySet()) {
                for (ApprovalActionConfig__mdt action : actionsByStep.get(stepDevName)) addAction(String.isBlank(stepDevName) ? null : stepDevName, action);
            }
        }

        ProcessDefinition(String processName) {
            List<ApprovalProcessConfig__mdt> configs = [SELECT DeveloperName, MasterLabel, ObjectType__c, TargetLabelFieldApiName__c, EntryCriteria__c, SubmitPermission__c
                                                        FROM ApprovalProcessConfig__mdt
                                                        WHERE DeveloperName = :processName LIMIT 1];
            if (configs.isEmpty()) throw new ApprovalException('No configuration found for the approval process: ' + processName);
            config = configs[0];

            steps = [SELECT Id, DeveloperName, StepLabel__c, StepOrder__c, ApprovalMode__c, EntryCriteria__c
                     FROM ApprovalStepConfig__mdt
                     WHERE ProcessConfig__r.DeveloperName = :processName
                     ORDER BY StepOrder__c ASC];
            if (steps.isEmpty()) throw new ApprovalException('No step configuration found for process: ' + processName);

            Set<String> stepNames = new Set<String>();
            for (ApprovalStepConfig__mdt step : steps) stepNames.add(step.DeveloperName);
            List<ApprovalActionConfig__mdt> processActions = [SELECT DeveloperName, ActionKind__c, ActionType__c, EntryCriteria__c, TargetFieldApiName__c, FieldValue__c, ActionClass__c,
                                                                     CustomEmailAlert__r.DeveloperName, NotifyCurrentStepApprovers__c, NotifyNextStepApprovers__c, NotifySubmitter__c, NotifyRecordOwner__c
                                                              FROM ApprovalActionConfig__mdt
                                                              WHERE IsActive__c = true AND ProcessConfig__r.DeveloperName = :processName AND ActionType__c IN :PROCESS_ACTION_TYPES
                                                              ORDER BY ExecutionOrder__c ASC];
            for (ApprovalActionConfig__mdt action : processActions) addAction(null, action);
            List<ApprovalActionConfig__mdt> stepActions = [SELECT DeveloperName, ActionKind__c, ActionType__c, EntryCriteria__c, TargetFieldApiName__c, FieldValue__c, ActionClass__c, StepConfig__r.DeveloperName,
                                                                  CustomEmailAlert__r.DeveloperName, NotifyCurrentStepApprovers__c, NotifyNextStepApprovers__c, NotifySubmitter__c, NotifyRecordOwner__c
                                                           FROM ApprovalActionConfig__mdt
                                                           WHERE IsActive__c = true AND StepConfig__r.DeveloperName IN :stepNames
                                                           ORDER BY ExecutionOrder__c ASC];
            for (ApprovalActionConfig__mdt action : stepActions) {
                if (!PROCESS_ACTION_TYPES.contains(action.ActionType__c)) addAction(action.StepConfig__r.DeveloperName, action);
            }
        }

        // Active actions of a step (stepDevName) or of the process (null) for an action type, in execution order
        public List<ApprovalActionConfig__mdt> getActions(String stepDevName, String actionType) {
            return actionsByKey.get(getKey(stepDevName, actionType)) ?? new List<ApprovalActionConfig__mdt>();
        }

        public ApprovalStepConfig__mdt getStep(String stepDevName) {
            for (ApprovalStepConfig__mdt step : steps) {
                if (step.DeveloperName == stepDevName) return step;
            }
            throw new ApprovalException('Step ' + stepDevName + ' is no longer configured in the process ' + config.DeveloperName + '.');
        }

        public List<ApprovalStepConfig__mdt> getStepsAfter(Decimal stepOrder) {
            List<ApprovalStepConfig__mdt> result = new List<ApprovalStepConfig__mdt>();
            for (ApprovalStepConfig__mdt step : steps) {
                if (step.StepOrder__c > stepOrder) result.add(step);
            }
            return result;
        }

        // Every criteria of the process (process, steps, actions): compiled together so the record is queried once with all the fields they read
        public List<String> getCriteriaTexts() {
            List<String> texts = new List<String>{ config.EntryCriteria__c };
            for (ApprovalStepConfig__mdt step : steps) texts.add(step.EntryCriteria__c);
            for (List<ApprovalActionConfig__mdt> actions : actionsByKey.values()) {
                for (ApprovalActionConfig__mdt action : actions) texts.add(action.EntryCriteria__c);
            }
            return texts;
        }

        private void addAction(String stepDevName, ApprovalActionConfig__mdt action) {
            String key = getKey(stepDevName, action.ActionType__c);
            if (!actionsByKey.containsKey(key)) actionsByKey.put(key, new List<ApprovalActionConfig__mdt>());
            actionsByKey.get(key).add(action);
        }

        private String getKey(String stepDevName, String actionType) {
            return (stepDevName ?? '') + '|' + actionType;
        }
    }

    // Formula criteria (process, step, action) evaluated on the approved record with FormulaEvaluatorService; the record is queried once with every field they read, again after refresh()
    private class RecordCriteria {
        private Id recordId;
        private Schema.SObjectType objectType;
        private FormulaEvaluatorService.Context context;
        private Set<String> queryFields;
        private SObject record;

        RecordCriteria(Id recordId, List<String> texts) {
            this.recordId = recordId;
            objectType = recordId.getSObjectType();
            context = new FormulaEvaluatorService.Context(objectType);
            List<FormulaEvaluatorService> formulas = new List<FormulaEvaluatorService>();
            for (String text : texts) formulas.add(FormulaEvaluatorService.compile(context, text));
            queryFields = FormulaEvaluatorService.getQueryFields(formulas, null);
            queryFields.addAll(getFormulaFieldInputs(objectType, queryFields, '', 0));
        }

        // True when the formula is blank or returns true on the record
        public Boolean isMet(String text) {
            if (String.isBlank(text)) return true;
            if (record == null) {
                List<SObject> records = FormulaEvaluatorService.queryRecords(objectType, new Set<Id>{ recordId }, queryFields, AccessLevel.SYSTEM_MODE);
                if (records.isEmpty()) throw new ApprovalException('Record ' + recordId + ' not found.');
                record = records[0];
            }
            return FormulaEvaluatorService.compile(context, text).evaluateBoolean(record);
        }

        // The record changed (field updates): the next criteria read it again
        public void refresh() {
            record = null;
        }
    }

    // What the actions of one moment know: the record, the submitter, the approvers of the moment, the comments and the step concerned
    private class ActionContext {
        public ProcessDefinition process;
        public RecordCriteria criteria;
        public Id targetRecordId;
        public Id submittedById;
        public Id actorId = UserInfo.getUserId();
        public String comments;
        public String stepLabel;
        public Set<Id> currentApproverIds = new Set<Id>();
        public Set<Id> nextApproverIds;

        ActionContext(ProcessDefinition process, RecordCriteria criteria, Id targetRecordId, Id submittedById, String comments) {
            this.process        = process;
            this.criteria       = criteria;
            this.targetRecordId = targetRecordId;
            this.submittedById  = submittedById;
            this.comments       = comments;
        }

        // The step just entered becomes the moment's step: its approvers are the current ones
        public void enterStep(NextStep step) {
            currentApproverIds = step.getApproverIds();
            nextApproverIds    = null;
            stepLabel          = step.step.StepLabel__c;
        }

        public ActionContext cloneContext() {
            ActionContext copy = new ActionContext(process, criteria, targetRecordId, submittedById, comments);
            copy.stepLabel          = stepLabel;
            copy.currentApproverIds = new Set<Id>(currentApproverIds);
            copy.nextApproverIds    = nextApproverIds;
            return copy;
        }

        // Context passed to IApprovalAction classes
        public Map<String, Object> toMap() {
            return new Map<String, Object>{
                'submittedById'      => submittedById,
                'currentApproverIds' => new List<Id>(currentApproverIds),
                'nextApproverIds'    => nextApproverIds != null ? new List<Id>(nextApproverIds) : null,
                'comments'           => comments,
                'stepLabel'          => stepLabel
            };
        }

        // Replacement tokens of the approval emails (comments escaped: they are written into an HTML body)
        public Map<String, String> getTokens() {
            return new Map<String, String>{
                TOKEN_COMMENTS => String.isBlank(comments) ? '' : comments.escapeHtml4(),
                TOKEN_STEP     => stepLabel ?? '',
                TOKEN_ACTOR    => UserInfo.getName(),
                TOKEN_LINK     => URL.getOrgDomainUrl().toExternalForm() + '/' + targetRecordId
            };
        }
    }
}