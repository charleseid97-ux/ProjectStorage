/** ──────────────────────────────────────
 * @description Approval lock of the custom approval engine (US-20095): blocks users' edits of a record locked by an approval. Called from the before-update trigger of each locked object (Grid__c, Disclaimer__c, Convention__c).
 *              A lock (ApprovalLockConfig__mdt) belongs to an approval process (ProcessConfig__c; its ObjectType__c is the locked object) and applies to a record when:
 *                  - pending rule (always): the record has a Pending CustomApproval__c of that process (one at most: CustomApprovalTriggerHandler);
 *                  - status rule (optional): the old value of StatusFieldApiName__c is one of LockingStatuses__c, whatever the process (e.g. an Approved Grid stays locked). A change of the status field itself is allowed.
 *              Several locks can apply to one record: a field change is blocked when any of them blocks it. Each lock has its exemptions (ApprovalLockFieldExemptionConfig__mdt): General, User, Queue or CurrentApprovers
 *                  (whoever can act on the record's pending step, CustomApprovalHistoryUtility.getCurrentApproverIds); ExemptFields__c lists fields, or * for every field. EnforceLockOnAdmins__c off: admins bypass the lock.
 *              Never applied to the approval engine's own updates (bypass) nor in async Apex (batch, queueable, future, scheduled): like the standard approval lock, only users' edits are blocked.
 *              System fields, formula, roll-up and auto-number fields are never checked.
 * @author Charles EID
 * @testClass CustomApprovalLockUtilityTest
 * @coverage 99%   [01-12-26]
 ────────────────────────────────────── */
public without sharing class CustomApprovalLockUtility {

    private static final Set<String> LOCK_SYSTEM_FIELDS = new Set<String>{'id', 'createdbyid', 'createddate', 'lastmodifiedbyid', 'lastmodifieddate', 'systemmodstamp', 'isdeleted', 'lastactivitydate', 'lastreferenceddate', 'lastvieweddate'};
    private static final String ALL_FIELDS = '*';
    private static final String SCOPE_GENERAL           = 'General';
    private static final String SCOPE_USER              = 'User';
    private static final String SCOPE_QUEUE             = 'Queue';
    private static final String SCOPE_CURRENT_APPROVERS = 'CurrentApprovers';

    public static Boolean bypass = false; // True while the approval engine updates records itself (field updates, Apex actions): its own changes are never blocked
    @TestVisible
    private static List<LockRule> testRules; // Locks used instead of the deployed ApprovalLockConfig__mdt records (the deployed records can change in any org)
    @TestVisible
    private static Boolean testIsAdministrator; // Tests: the current user's admin status, without creating an admin user (profile names and required user fields differ between orgs)
    private static Map<String, List<LockRule>> rulesByObject = new Map<String, List<LockRule>>();
    private static Map<Schema.SObjectType, Map<String, String>> labelsByFieldByType = new Map<Schema.SObjectType, Map<String, String>>();

    // Adds an error on each record whose changed fields are locked for the current user
    public static void enforce(List<SObject> newRecords, Map<Id, SObject> oldRecords) {
        if (bypass || newRecords == null || newRecords.isEmpty() || isAsync()) return;
        Schema.SObjectType objectType = newRecords[0].getSObjectType();
        List<LockRule> rules = getRules(String.valueOf(objectType));
        if (rules.isEmpty()) return;
        if (exemptsAdministrators(rules) && isAdministrator()) return;

        Set<Id> recordIds = new Map<Id, SObject>(newRecords).keySet();
        Map<Id, Set<String>> pendingProcessesById = getPendingProcesses(recordIds);
        CurrentUser user = new CurrentUser(recordIds, rules);
        Map<String, String> labelsByField = getCheckableFields(objectType);

        for (SObject newRecord : newRecords) {
            SObject oldRecord = oldRecords.get(newRecord.Id);
            Set<String> blockedLabels = new Set<String>();
            String reason;
            for (LockRule rule : rules) {
                String ruleReason = rule.getLockReason(newRecord, oldRecord, pendingProcessesById.get(newRecord.Id));
                if (ruleReason == null || (!rule.enforceOnAdmins && isAdministrator())) continue;

                Set<String> exemptFields = user.getExemptFields(rule, newRecord.Id);
                if (exemptFields.contains(ALL_FIELDS)) continue;
                Integer blockedBefore = blockedLabels.size();
                for (String field : labelsByField.keySet()) {
                    if (!exemptFields.contains(field) && newRecord.get(field) != oldRecord.get(field)) blockedLabels.add(labelsByField.get(field));
                }
                if (reason == null && blockedLabels.size() > blockedBefore) reason = ruleReason;
            }
            if (!blockedLabels.isEmpty()) newRecord.addError(reason + ' Blocked field change(s): ' + String.join(new List<String>(blockedLabels), ', ') + '.');
        }
    }

    // Like the standard approval lock, only users' edits are blocked: never in batch, queueable, future or scheduled Apex
    private static Boolean isAsync() {
        return System.isBatch() || System.isQueueable() || System.isFuture() || System.isScheduled();
    }

    // True when no lock of the object applies to admins (EnforceLockOnAdmins__c off on all of them): an admin's update then reads no approval
    private static Boolean exemptsAdministrators(List<LockRule> rules) {
        for (LockRule rule : rules) {
            if (rule.enforceOnAdmins) return false;
        }
        return true;
    }

    private static Boolean isAdministrator() {
        return testIsAdministrator ?? CustomApprovalHistoryUtility.isAdministrator(UserInfo.getUserId());
    }

    // Active locks of an object (the object of their process), with their active exemptions; read once per transaction
    private static List<LockRule> getRules(String objectApiName) {
        if (testRules != null) return testRules;
        if (rulesByObject.containsKey(objectApiName)) return rulesByObject.get(objectApiName);

        Map<Id, LockRule> rulesById = new Map<Id, LockRule>();
        for (ApprovalLockConfig__mdt config : [SELECT Id, ProcessConfig__r.DeveloperName, ProcessConfig__r.ObjectType__c, StatusFieldApiName__c, LockingStatuses__c, EnforceLockOnAdmins__c
                                               FROM ApprovalLockConfig__mdt
                                               WHERE Active__c = true]) {
            if (objectApiName.equalsIgnoreCase(config.ProcessConfig__r?.ObjectType__c)) rulesById.put(config.Id, new LockRule(config.ProcessConfig__r.DeveloperName, config.StatusFieldApiName__c, config.LockingStatuses__c, config.EnforceLockOnAdmins__c));
        }
        if (!rulesById.isEmpty()) {
            for (ApprovalLockFieldExemptionConfig__mdt row : [SELECT LockConfig__c, ScopeType__c, AssigneeValue__c, ExemptFields__c
                                                              FROM ApprovalLockFieldExemptionConfig__mdt
                                                              WHERE LockConfig__c IN :rulesById.keySet()
                                                                AND Active__c = true]) {
                rulesById.get(row.LockConfig__c).exemptions.add(new Exemption(row.ScopeType__c, row.AssigneeValue__c, row.ExemptFields__c));
            }
        }
        rulesByObject.put(objectApiName, rulesById.values());
        return rulesById.values();
    }

    // Processes of the Pending approvals of each record
    private static Map<Id, Set<String>> getPendingProcesses(Set<Id> recordIds) {
        Map<Id, Set<String>> result = new Map<Id, Set<String>>();
        Set<String> recordIdTexts = new Set<String>();
        for (Id recordId : recordIds) recordIdTexts.add(String.valueOf(recordId));

        for (CustomApproval__c approval : [SELECT TargetRecordId__c, ProcessDeveloperName__c
                                           FROM CustomApproval__c
                                           WHERE Status__c = :CustomApprovalHistoryUtility.STATUS_PENDING
                                             AND TargetRecordId__c IN :recordIdTexts]) {
            Id recordId = (Id) approval.TargetRecordId__c;
            if (!result.containsKey(recordId)) result.put(recordId, new Set<String>());
            result.get(recordId).add(approval.ProcessDeveloperName__c);
        }
        return result;
    }

    // Fields a lock compares (lower-case API name => label), from the object's schema so a field cleared to null is still checked: no system, formula, roll-up or auto-number field
    private static Map<String, String> getCheckableFields(Schema.SObjectType objectType) {
        if (labelsByFieldByType.containsKey(objectType)) return labelsByFieldByType.get(objectType);

        Map<String, String> labelsByField = new Map<String, String>();
        Map<String, Schema.SObjectField> fieldTokens = objectType.getDescribe().fields.getMap();
        for (String fieldName : fieldTokens.keySet()) {
            if (LOCK_SYSTEM_FIELDS.contains(fieldName.toLowerCase())) continue;
            Schema.DescribeFieldResult fieldDescribe = fieldTokens.get(fieldName).getDescribe();
            if (fieldDescribe.isCalculated() || fieldDescribe.isAutoNumber()) continue;
            labelsByField.put(fieldName.toLowerCase(), fieldDescribe.getLabel());
        }
        labelsByFieldByType.put(objectType, labelsByField);
        return labelsByField;
    }

    private static List<String> splitLines(String text) {
        List<String> result = new List<String>();
        if (String.isBlank(text)) return result;
        for (String entry : text.split('\r\n|\r|\n')) {
            if (String.isNotBlank(entry)) result.add(entry.trim());
        }
        return result;
    }

    private static Set<String> toLowerCase(List<String> values) {
        Set<String> result = new Set<String>();
        for (String value : values) result.add(value.toLowerCase());
        return result;
    }

    // ─── Inner classes ────────────────────────────────────────────────────────────
    // One lock: its process (pending rule), its optional status rule, whether admins are locked too, and its exemptions
    @TestVisible
    private class LockRule {
        public String processName;
        public String statusField;
        public Set<String> lockingStatuses;
        public Boolean enforceOnAdmins;
        public List<Exemption> exemptions = new List<Exemption>();

        public LockRule(String processName, String statusField, String lockingStatuses, Boolean enforceOnAdmins) {
            this.processName     = processName;
            this.statusField     = String.isBlank(statusField) ? null : statusField.trim();
            this.lockingStatuses = toLowerCase(splitLines(lockingStatuses));
            this.enforceOnAdmins = enforceOnAdmins == true;
        }

        // Why the record is locked by this rule (message start), or null when it isn't
        public String getLockReason(SObject newRecord, SObject oldRecord, Set<String> pendingProcesses) {
            if (pendingProcesses != null && pendingProcesses.contains(processName)) return 'This record is locked while its approval is in progress and cannot be edited.';
            if (statusField == null) return null;

            String oldStatus = (String) oldRecord.get(statusField);
            if (oldStatus == null || !lockingStatuses.contains(oldStatus.toLowerCase())) return null;
            if ((String) newRecord.get(statusField) != oldStatus) return null;
            return 'This record is locked while in \'' + oldStatus + '\' status and cannot be edited.';
        }
    }

    // One exemption row: who (scope + assignees) may change which fields (lower-case, * = every field)
    @TestVisible
    private class Exemption {
        public String scope;
        public List<String> assignees;
        public Set<String> fields;

        public Exemption(String scope, String assignees, String fields) {
            this.scope     = scope;
            this.assignees = splitLines(assignees);
            this.fields    = toLowerCase(splitLines(fields));
        }
    }

    // The user editing: queues and current-approver status resolved once and only when an exemption needs them
    private class CurrentUser {
        private Id userId = UserInfo.getUserId();
        private String username = UserInfo.getUsername();
        private Set<Id> recordIds;
        private List<LockRule> rules;
        private Set<String> memberQueueNames;
        private Map<Id, Set<Id>> currentApproversById;

        CurrentUser(Set<Id> recordIds, List<LockRule> rules) {
            this.recordIds = recordIds;
            this.rules     = rules;
        }

        // Fields this user may change on the record under a rule: system fields plus the fields of every exemption that applies to them
        public Set<String> getExemptFields(LockRule rule, Id recordId) {
            Set<String> result = new Set<String>(LOCK_SYSTEM_FIELDS);
            for (Exemption exemption : rule.exemptions) {
                if (appliesTo(exemption, recordId)) result.addAll(exemption.fields);
            }
            return result;
        }

        private Boolean appliesTo(Exemption exemption, Id recordId) {
            if (exemption.scope == SCOPE_GENERAL) return true;
            if (exemption.scope == SCOPE_USER) return toLowerCase(exemption.assignees).contains(username.toLowerCase());
            if (exemption.scope == SCOPE_QUEUE) {
                Set<String> memberQueues = toLowerCase(exemption.assignees);
                memberQueues.retainAll(getMemberQueueNames());
                return !memberQueues.isEmpty();
            }
            if (exemption.scope == SCOPE_CURRENT_APPROVERS) return getCurrentApprovers().get(recordId)?.contains(userId) == true;
            return false;
        }

        // Lower-case DeveloperNames of the Queue exemptions' queues this user belongs to (directly, through a public group or a role)
        private Set<String> getMemberQueueNames() {
            if (memberQueueNames != null) return memberQueueNames;
            memberQueueNames = new Set<String>();
            Set<String> queueNames = new Set<String>();
            for (LockRule rule : rules) {
                for (Exemption exemption : rule.exemptions) {
                    if (exemption.scope == SCOPE_QUEUE) queueNames.addAll(exemption.assignees);
                }
            }
            Map<Id, Group> queuesById = new Map<Id, Group>([SELECT Id, DeveloperName FROM Group WHERE DeveloperName IN :queueNames AND Type = 'Queue']);
            Map<Id, List<Id>> membersByQueue = QueueMemberService.resolveMembers(queuesById.keySet());
            for (Id queueId : membersByQueue.keySet()) {
                if (membersByQueue.get(queueId).contains(userId)) memberQueueNames.add(queuesById.get(queueId).DeveloperName.toLowerCase());
            }
            return memberQueueNames;
        }

        private Map<Id, Set<Id>> getCurrentApprovers() {
            if (currentApproversById == null) currentApproversById = CustomApprovalHistoryUtility.getCurrentApproverIds(recordIds);
            return currentApproversById;
        }
    }
}