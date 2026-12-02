/** ──────────────────────────────────────
 * @description AuraEnabled controller for the Custom Approval History LWC.
 *              Exposes approval history retrieval, approval/rejection/recall actions,
 *              and process submission to the front-end. Resolves user and queue-based
 *              permissions to determine which actions the current user may take.
 *              US-20095: lookup mode (lookupFieldApiName, e.g. Agreement__c on the Grid page): the approvals of the record the lookup points to are listed too, always read-only
 *              (no approve, reject or recall from them), with that record's Id and object label for the "Go to" button.
 * @author Charles EID
 * @testClass CustomApprovalHistoryControllerTest
 * @coverage 92%   [01-12-26]
 * @lastModifiedBy Charles EID   [30-11-26]
 ────────────────────────────────────── */
public without sharing class CustomApprovalHistoryController {

    // ─── getApprovalHistory ──────────────────────────────────────────────────────
    // History of the record, plus, when lookupFieldApiName is set, the read-only history of the record that lookup points to
    @AuraEnabled(cacheable=false)
    public static ApprovalHistoryResult getApprovalHistory(Id recordId, String lookupFieldApiName) {
        ApprovalHistoryResult result = new ApprovalHistoryResult();
        result.rows               = new List<ApprovalRow>();
        result.canApproveOrReject = false;
        result.canRecall          = false;
        result.processStatus      = null;
        result.hasLookupRows      = false;

        if (recordId == null) return result;

        String ownTargetId = String.valueOf(recordId);
        Set<String> targetIds = new Set<String>{ ownTargetId };
        Id lookupRecordId = resolveLookupRecordId(recordId, lookupFieldApiName);
        if (lookupRecordId != null) {
            targetIds.add(String.valueOf(lookupRecordId));
            result.lookupRecordId    = lookupRecordId;
            result.lookupObjectLabel = lookupRecordId.getSObjectType().getDescribe().getLabel();
        }

        List<CustomApproval__c> approvals = [SELECT Id, Status__c, SubmittedBy__c, ProcessDeveloperName__c, CreatedDate, Comments__c, TECH_ReadOnly__c, TargetRecordId__c
                                             FROM CustomApproval__c
                                             WHERE TargetRecordId__c IN :targetIds
                                             ORDER BY CreatedDate DESC];
        if (approvals.isEmpty()) return result;

        Set<Id> approvalIds = new Map<Id, CustomApproval__c>(approvals).keySet();
        Id currentUserId    = UserInfo.getUserId();
        Boolean isAdmin     = CustomApprovalHistoryUtility.isAdministrator(currentUserId);

        List<CustomApprovalStep__c> steps = [SELECT Id, CustomApproval__c, StepLabel__c, StepDeveloperName__c, Status__c,
                                                    AssignedTo__c, AssignedToName__c, OriginalAssignedTo__c, OriginalAssignedToName__c,
                                                    ActualApprover__r.Name, Comments__c, ActionDate__c, IsCurrentStep__c,
                                                    CustomApproval__r.ProcessDeveloperName__c, CustomApproval__r.TECH_ReadOnly__c, CustomApproval__r.TargetRecordId__c, CreatedDate
                                             FROM CustomApprovalStep__c
                                             WHERE CustomApproval__c IN :approvalIds
                                             ORDER BY CustomApproval__r.CreatedDate DESC, ActionDate__c ASC NULLS LAST, CreatedDate ASC];

        Boolean canApproveOrReject = false;
        Boolean canRecall          = false;

        Set<Id> queueIdsToCheck = new Set<Id>();
        for (CustomApprovalStep__c s : steps) {
            if (s.IsCurrentStep__c && String.isNotBlank(s.AssignedTo__c) && s.AssignedTo__c.startsWith('00G')) {
                queueIdsToCheck.add((Id) s.AssignedTo__c);
            }
        }
        Map<Id, List<Id>> resolvedQueueMembers = QueueMemberService.resolveMembers(queueIdsToCheck);

        Set<String> processDevNames = new Set<String>();
        for (CustomApproval__c a : approvals) {
            processDevNames.add(a.ProcessDeveloperName__c);
        }
        Map<String, Boolean> stepDevNameHasUserInput = CustomApprovalHistoryUtility.buildStepConfigMap(processDevNames);

        for (CustomApprovalStep__c s : steps) {
            ApprovalRow row = buildRow(s);
            row.isFromLookup = s.CustomApproval__r?.TargetRecordId__c != ownTargetId;
            if (row.isFromLookup) result.hasLookupRows = true;
            // Lines of the looked-up record are read-only: they are acted on from that record's page
            if (s.IsCurrentStep__c && !row.isFromLookup) {
                Boolean rowCanApprove = false;
                Boolean isReadOnly = s.CustomApproval__r?.TECH_ReadOnly__c == true;
                if (!isReadOnly) {
                    if (isAdmin) {
                        rowCanApprove = true;
                    }
                    else if (String.isNotBlank(s.AssignedTo__c)) {
                        Id assignedId = (Id) s.AssignedTo__c;
                        String prefix = String.valueOf(assignedId).left(3);
                        if (prefix == '005' && assignedId == currentUserId) {
                            rowCanApprove = true;
                        }
                        else if (prefix == '00G') {
                            List<Id> members = resolvedQueueMembers.get(assignedId);
                            rowCanApprove = members != null && members.contains(currentUserId);
                        }
                    }
                }
                row.canApproveOrReject = rowCanApprove;
                row.nextApproverSource = stepDevNameHasUserInput.get(s.StepDeveloperName__c) == true ? 'UserInput' : null;
                if (rowCanApprove) canApproveOrReject = true;
            }
            else {
                row.canApproveOrReject = false;
            }
            result.rows.add(row);
        }

        for (CustomApproval__c a : approvals) {
            if (!canRecall && a.TargetRecordId__c == ownTargetId && a.Status__c == 'Pending' && a.TECH_ReadOnly__c != true && (isAdmin || a.SubmittedBy__c == currentUserId)) {
                canRecall = true;
            }
        }

        result.canApproveOrReject = canApproveOrReject;
        result.canRecall          = canRecall;
        result.processStatus      = approvals[0].Status__c;
        return result;
    }

    // ─── processApproval ────────────────────────────────────────────────────────
    @AuraEnabled(cacheable=false)
    public static CustomApprovalHistoryUtility.ProcessResult processApproval(Id workItemId, String action, String comments, List<Id> nextApproverIds) {
        return CustomApprovalHistoryUtility.processApproval(workItemId, action, comments, nextApproverIds);
    }

    // ─── submitForApproval ──────────────────────────────────────────────────────
    @AuraEnabled(cacheable=false)
    public static CustomApprovalHistoryUtility.ProcessResult submitForApproval(Id recordId, String processName, String comments) {
        return CustomApprovalHistoryUtility.submitForApproval(recordId, processName, comments);
    }

    // ─── Row builder ────────────────────────────────────────────────────────────
    private static ApprovalRow buildRow(CustomApprovalStep__c s) {
        ApprovalRow row       = new ApprovalRow();
        row.id                = s.Id;
        row.stepId            = s.IsCurrentStep__c ? s.Id : null;
        row.stepName          = String.isNotBlank(s.StepLabel__c) ? s.StepLabel__c : s.StepDeveloperName__c;
        row.stepDate          = s.ActionDate__c != null ? s.ActionDate__c : s.CreatedDate;
        row.stepDateFormatted = formatDatetime(row.stepDate);
        row.status            = s.Status__c;
        row.assignedTo        = String.isNotBlank(s.OriginalAssignedToName__c) ? s.OriginalAssignedToName__c : s.AssignedToName__c;
        row.actualApprover    = s.ActualApprover__r?.Name;
        row.comments          = s.Comments__c;
        row.isPending         = s.IsCurrentStep__c;
        row.processName       = s.CustomApproval__r?.ProcessDeveloperName__c;
        return row;
    }

    // Record the lookup field points to (a lookup of the record's object, e.g. Agreement__c on Grid__c); null when no field is set or the lookup is empty
    private static Id resolveLookupRecordId(Id recordId, String lookupFieldApiName) {
        if (String.isBlank(lookupFieldApiName)) return null;
        Schema.SObjectType objectType = recordId.getSObjectType();
        Schema.SObjectField field = objectType.getDescribe().fields.getMap().get(lookupFieldApiName.trim());
        if (field == null || field.getDescribe().getType() != Schema.DisplayType.REFERENCE) {
            AuraHandledException e = new AuraHandledException('');
            e.setMessage('Approval History: "' + lookupFieldApiName + '" is not a lookup field of ' + objectType + '. Fix the Lookup Field API Name of the component in Lightning App Builder.');
            throw e;
        }
        String fieldName = field.getDescribe().getName();
        SObject record = Database.query('SELECT ' + fieldName + ' FROM ' + objectType + ' WHERE Id = :recordId LIMIT 1');
        return (Id) record.get(fieldName);
    }

    private static String formatDatetime(Datetime dt) {
        if (dt == null) return '';
        return dt.format('dd/MM/yyyy HH:mm');
    }

    // ─── Wrapper classes ────────────────────────────────────────────────────────
    public class ApprovalRow {
        @AuraEnabled public String   id;
        @AuraEnabled public String   stepId;
        @AuraEnabled public String   stepName;
        @AuraEnabled public Datetime stepDate;
        @AuraEnabled public String   stepDateFormatted;
        @AuraEnabled public String   status;
        @AuraEnabled public String   assignedTo;
        @AuraEnabled public String   actualApprover;
        @AuraEnabled public String   comments;
        @AuraEnabled public Boolean  isPending;
        @AuraEnabled public Boolean  canApproveOrReject;
        @AuraEnabled public String   processName;
        @AuraEnabled public String   nextApproverSource;
        @AuraEnabled public Boolean  isFromLookup;
    }

    public class ApprovalHistoryResult {
        @AuraEnabled public List<ApprovalRow> rows;
        @AuraEnabled public Boolean canApproveOrReject;
        @AuraEnabled public Boolean canRecall;
        @AuraEnabled public String  processStatus;
        @AuraEnabled public Boolean hasLookupRows;
        @AuraEnabled public Id      lookupRecordId;
        @AuraEnabled public String  lookupObjectLabel;
    }
}