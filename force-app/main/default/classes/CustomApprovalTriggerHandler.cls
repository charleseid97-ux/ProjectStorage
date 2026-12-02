/** ──────────────────────────────────────
 * @description Trigger handler for CustomApproval__c (US-20095): one approval at a time per record. A CustomApproval__c inserted as Pending is refused (label CustomApproval_AlreadyPending)
 *              when its target record already has a Pending custom approval (in the database or earlier in the same insert) or, while the standard processes still run, a Pending standard approval.
 *              Guards every way of starting an approval (approval engine, Grid Builder, anonymous Apex, data loads); the engine shows the error to the user.
 * @author Charles EID
 * @testClass CustomApprovalHistoryUtilityTest
 * @coverage 78%   [01-12-26]
────────────────────────────────────── */
public without sharing class CustomApprovalTriggerHandler implements ITriggerHandler {

    public static Boolean triggerDisabled = false;

    public void BeforeInsert(List<SObject> newItems) {
        if (PAD.canTrigger('CustomApprovalAlreadyPending')) preventSecondPendingApproval((List<CustomApproval__c>) newItems);
    }

    public void BeforeUpdate(Map<Id, SObject> newItems, Map<Id, SObject> oldItems) { }

    public void BeforeDelete(Map<Id, SObject> oldItems) { }

    public void AfterInsert(Map<Id, SObject> newItems) { }

    public void AfterUpdate(Map<Id, SObject> newItems, Map<Id, SObject> oldItems) { }

    public void AfterDelete(Map<Id, SObject> oldItems) { }

    public void AfterUndelete(Map<Id, SObject> oldItems) { }

    public Boolean isDisabled() {
        if (PAD.canTrigger('CustomApprovalTrigger')) return triggerDisabled;
        return true;
    }

    // Refuses a Pending approval on a record that already has one (custom or standard), or a second one on the same record in the same insert
    private static void preventSecondPendingApproval(List<CustomApproval__c> approvals) {
        Set<String> targetIds = new Set<String>();
        for (CustomApproval__c approval : approvals) {
            if (approval.Status__c == CustomApprovalHistoryUtility.STATUS_PENDING && String.isNotBlank(approval.TargetRecordId__c)) targetIds.add(approval.TargetRecordId__c);
        }
        if (targetIds.isEmpty()) return;

        Set<String> busyTargetIds = new Set<String>();
        for (CustomApproval__c pending : [SELECT TargetRecordId__c FROM CustomApproval__c WHERE Status__c = :CustomApprovalHistoryUtility.STATUS_PENDING AND TargetRecordId__c IN :targetIds]) {
            busyTargetIds.add(pending.TargetRecordId__c);
        }
        busyTargetIds.addAll(getTargetIdsInStandardApproval(targetIds));

        for (CustomApproval__c approval : approvals) {
            if (approval.Status__c != CustomApprovalHistoryUtility.STATUS_PENDING || String.isBlank(approval.TargetRecordId__c)) continue;
            if (busyTargetIds.contains(approval.TargetRecordId__c)) {
                approval.addError(Label.CustomApproval_AlreadyPending);
            }
            else {
                busyTargetIds.add(approval.TargetRecordId__c);
            }
        }
    }

    // ─── Standard approval processes — remove once they are all deactivated (US-20095) ─────────
    // Targets with a Pending standard approval (ProcessInstance)
    private static Set<String> getTargetIdsInStandardApproval(Set<String> targetIds) {
        Set<String> result = new Set<String>();
        List<Id> ids = new List<Id>();
        for (String targetId : targetIds) {
            try {
                ids.add(Id.valueOf(targetId));
            }
            catch (StringException e) {
                continue;
            }
        }
        for (ProcessInstance instance : [SELECT TargetObjectId FROM ProcessInstance WHERE Status = 'Pending' AND TargetObjectId IN :ids]) {
            result.add(String.valueOf(instance.TargetObjectId));
        }
        return result;
    }
}