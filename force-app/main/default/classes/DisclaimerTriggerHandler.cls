/** ──────────────────────────────────────
 * @description Trigger handler for Disclaimer__c.
 *              Before update: the approval lock (CustomApprovalLockUtility, PAD switch DisclaimerApprovalLock). The whole trigger is switched off by PAD DisclaimerTrigger or triggerDisabled.
 * @author Charles EID
 * @testClass DisclaimerTriggerHandlerTest
 * @coverage 93%   [01-12-26]
 * @lastModifiedBy Charles EID   [30-11-26]
────────────────────────────────────── */
public without sharing class DisclaimerTriggerHandler implements ITriggerHandler {
    public static Boolean triggerDisabled = false;

    public void BeforeInsert(List<SObject> newItems) { }

    public void BeforeUpdate(Map<Id, SObject> newItems, Map<Id, SObject> oldItems) {
        if (PAD.canTrigger('DisclaimerApprovalLock')) {
            CustomApprovalLockUtility.enforce(newItems.values(), oldItems);
        }
    }

    public void BeforeDelete(Map<Id, SObject> oldItems) { }

    public void AfterInsert(Map<Id, SObject> newItems) { }

    public void AfterUpdate(Map<Id, SObject> newItems, Map<Id, SObject> oldItems) { }

    public void AfterDelete(Map<Id, SObject> oldItems) { }

    public void AfterUndelete(Map<Id, SObject> oldItems) { }

    public Boolean isDisabled() {
        if (PAD.canTrigger('DisclaimerTrigger')) {
            return triggerDisabled;
        }
        return true;
    }
}