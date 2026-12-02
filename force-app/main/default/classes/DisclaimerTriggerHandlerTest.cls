/** ──────────────────────────────────────
 * @description Tests of DisclaimerTriggerHandler: every Disclaimer__c trigger event goes through the handler, and an update runs the approval lock
 *              (CustomApprovalLockUtility on an in-memory lock, never the deployed ApprovalLockConfig__mdt records): a locked field change is blocked, the status transition is allowed.
 * @author Charles EID
 * @covers DisclaimerTriggerHandler   93%   [01-12-26]
 ────────────────────────────────────── */
@IsTest
private class DisclaimerTriggerHandlerTest {

    private static final String STATUS_APPROVED = 'Approved';
    private static final String STATUS_DRAFT    = 'Draft';

    @IsTest
    static void testTriggerEvents() {
        Disclaimer__c disclaimer = new Disclaimer__c(ApprovalStatus__c = STATUS_APPROVED, SelectedCountry__c = 'FR');
        insert disclaimer;
        CustomApprovalLockUtility.testRules = new List<CustomApprovalLockUtility.LockRule>{ new CustomApprovalLockUtility.LockRule('TestDisclaimerLock', 'ApprovalStatus__c', STATUS_APPROVED, true) };
        String lockError;

        Test.startTest();

        try {
            update new Disclaimer__c(Id = disclaimer.Id, SelectedCountry__c = 'UK');
        }
        catch (DmlException e) {
            lockError = e.getDmlMessage(0);
        }
        update new Disclaimer__c(Id = disclaimer.Id, ApprovalStatus__c = STATUS_DRAFT);
        delete disclaimer;
        undelete disclaimer;

        Test.stopTest();

        Disclaimer__c result = [SELECT ApprovalStatus__c, SelectedCountry__c FROM Disclaimer__c WHERE Id = :disclaimer.Id];
        Assert.isTrue(lockError?.contains('Blocked field change(s)') == true, 'An Approved Disclaimer is locked: ' + lockError);
        Assert.areEqual('FR', result.SelectedCountry__c, 'The blocked change is not saved');
        Assert.areEqual(STATUS_DRAFT, result.ApprovalStatus__c, 'The status transition itself is allowed');
    }
}
