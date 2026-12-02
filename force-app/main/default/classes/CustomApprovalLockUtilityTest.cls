/** ──────────────────────────────────────
 * @description Tests of the approval lock on in-memory locks (CustomApprovalLockUtility.testRules, never the deployed ApprovalLockConfig__mdt records):
 *              status rule (non-exempt field blocked, field cleared to null blocked, status transition allowed, General / User / Queue exemptions, queue non-member still blocked),
 *              pending rule (approval of the lock's process only, CurrentApprovers exemption with *, engine bypass) and admins (EnforceLockOnAdmins__c on and off).
 * @author Charles EID
 * @covers CustomApprovalLockUtility   99%   [01-12-26]
 ────────────────────────────────────── */
@IsTest
private class CustomApprovalLockUtilityTest {

    private static final String LOCK_PROCESS     = 'TestLockProcess';
    private static final String OTHER_PROCESS    = 'TestOtherLockProcess';
    private static final String STATUS_FIELD     = 'ApprovalStatus__c';
    private static final String LOCKING_STATUSES = 'Pending Approval\nApproved';
    private static final String STATUS_APPROVED  = 'Approved';
    private static final String QUEUE_NAME       = 'Test_Lock_Exempt_Queue';

    @TestSetup
    static void setupTestData() {
        GridTestSetupHelper.setupTestData();
    }

    @IsTest
    static void testStatusRule() {
        Group queue = new Group(Name = 'Test Lock Exempt Queue', DeveloperName = QUEUE_NAME, Type = 'Queue');
        insert queue;
        insert new GroupMember(GroupId = queue.Id, UserOrGroupId = UserInfo.getUserId());

        Id gridId = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1).Id;
        CustomApprovalLockUtility.LockRule rule = new CustomApprovalLockUtility.LockRule(LOCK_PROCESS, STATUS_FIELD, LOCKING_STATUSES, true);
        rule.exemptions.add(new CustomApprovalLockUtility.Exemption('General', null, 'Comment__c'));
        rule.exemptions.add(new CustomApprovalLockUtility.Exemption('User', UserInfo.getUsername(), 'BusinessBackground__c'));
        rule.exemptions.add(new CustomApprovalLockUtility.Exemption('Queue', QUEUE_NAME, 'ActiveGrid__c'));
        rule.exemptions.add(new CustomApprovalLockUtility.Exemption('Queue', 'Test_Lock_Queue_Not_Member', 'NextReviewDate__c'));
        CustomApprovalLockUtility.testRules = new List<CustomApprovalLockUtility.LockRule>{ rule };

        Test.startTest();

        Boolean endDateCleared = isBlocked(new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, EndDate__c = null), new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, EndDate__c = Date.today()));
        Boolean generalExempt = isBlocked(new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, Comment__c = 'New'), new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, Comment__c = 'Old'));
        Boolean userExempt = isBlocked(new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, BusinessBackground__c = 'New'), new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, BusinessBackground__c = 'Old'));
        Boolean queueMember = isBlocked(new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, ActiveGrid__c = false), new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, ActiveGrid__c = true));
        Boolean queueNonMember = isBlocked(new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, NextReviewDate__c = Date.today()), new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, NextReviewDate__c = null));
        Boolean statusTransition = isBlocked(new Grid__c(Id = gridId, ApprovalStatus__c = 'Rejected', EndDate__c = null), new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, EndDate__c = Date.today()));
        Boolean notLockingStatus = isBlocked(new Grid__c(Id = gridId, ApprovalStatus__c = 'Draft', EndDate__c = null), new Grid__c(Id = gridId, ApprovalStatus__c = 'Draft', EndDate__c = Date.today()));

        Test.stopTest();

        Assert.isTrue(endDateCleared, 'A field cleared to null on a locked record is blocked');
        Assert.isFalse(generalExempt, 'A General exemption lets everyone change its fields');
        Assert.isFalse(userExempt, 'A User exemption lets the listed usernames change its fields');
        Assert.isFalse(queueMember, 'A Queue exemption lets the queue members change its fields');
        Assert.isTrue(queueNonMember, 'A Queue exemption does not apply to a non-member');
        Assert.isFalse(statusTransition, 'A change of the status field itself is the approval transition: allowed');
        Assert.isFalse(notLockingStatus, 'A status outside the locking statuses does not lock');
    }

    @IsTest
    static void testPendingRule() {
        Id gridId = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1).Id;
        CustomApproval__c approval = new CustomApproval__c(TargetRecordId__c = String.valueOf(gridId), Status__c = 'Pending', SubmittedBy__c = UserInfo.getUserId(), ProcessDeveloperName__c = LOCK_PROCESS, CurrentStepDevName__c = 'TestLockStep');
        insert approval;
        insert new CustomApprovalStep__c(CustomApproval__c = approval.Id, StepDeveloperName__c = 'TestLockStep', StepLabel__c = 'Test Lock Step', Status__c = 'Pending', IsCurrentStep__c = true, AssignedTo__c = String.valueOf(UserInfo.getUserId()));
        Grid__c newGrid = new Grid__c(Id = gridId, Comment__c = 'Changed while pending');
        Grid__c oldGrid = new Grid__c(Id = gridId, Comment__c = 'Before');
        CustomApprovalLockUtility.LockRule pendingRule = new CustomApprovalLockUtility.LockRule(LOCK_PROCESS, null, null, true);

        Test.startTest();

        CustomApprovalLockUtility.testRules = new List<CustomApprovalLockUtility.LockRule>{ pendingRule };
        Boolean pendingBlocked = isBlocked(newGrid, oldGrid);
        CustomApprovalLockUtility.bypass = true;
        Boolean engineBlocked = isBlocked(newGrid, oldGrid);
        CustomApprovalLockUtility.bypass = false;
        pendingRule.exemptions.add(new CustomApprovalLockUtility.Exemption('CurrentApprovers', null, '*'));
        Boolean currentApproverBlocked = isBlocked(newGrid, oldGrid);
        CustomApprovalLockUtility.testRules = new List<CustomApprovalLockUtility.LockRule>{ new CustomApprovalLockUtility.LockRule(OTHER_PROCESS, null, null, true) };
        Boolean otherProcessBlocked = isBlocked(newGrid, oldGrid);

        Test.stopTest();

        Assert.isTrue(pendingBlocked, 'A pending approval of the lock\'s process locks the record');
        Assert.isFalse(engineBlocked, 'The approval engine\'s own updates are never blocked');
        Assert.isFalse(currentApproverBlocked, 'The current approver of the pending step may change every field (CurrentApprovers / *)');
        Assert.isFalse(otherProcessBlocked, 'A pending approval of another process does not trigger this lock');
    }

    @IsTest
    static void testAdmins() {
        Id gridId = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1).Id;
        Grid__c newGrid = new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, ActiveGrid__c = false);
        Grid__c oldGrid = new Grid__c(Id = gridId, ApprovalStatus__c = STATUS_APPROVED, ActiveGrid__c = true);

        Test.startTest();

        CustomApprovalLockUtility.testIsAdministrator = true;
        CustomApprovalLockUtility.testRules = new List<CustomApprovalLockUtility.LockRule>{ new CustomApprovalLockUtility.LockRule(LOCK_PROCESS, STATUS_FIELD, LOCKING_STATUSES, true) };
        Boolean adminLocked = isBlocked(newGrid, oldGrid);
        CustomApprovalLockUtility.testRules = new List<CustomApprovalLockUtility.LockRule>{ new CustomApprovalLockUtility.LockRule(LOCK_PROCESS, STATUS_FIELD, LOCKING_STATUSES, false) };
        Boolean adminFree = isBlocked(newGrid, oldGrid);
        CustomApprovalLockUtility.testIsAdministrator = false;
        Boolean nonAdminLocked = isBlocked(newGrid, oldGrid);

        Test.stopTest();

        Assert.isTrue(adminLocked, 'Enforce Lock on Admins checked: an administrator is blocked too');
        Assert.isFalse(adminFree, 'Enforce Lock on Admins unchecked: an administrator bypasses the lock');
        Assert.isTrue(nonAdminLocked, 'Enforce Lock on Admins unchecked: a non-administrator is still blocked');
    }

    // Runs the lock on a fresh copy of newRecord (no error left from a previous run) and tells whether it was blocked
    private static Boolean isBlocked(SObject newRecord, SObject oldRecord) {
        SObject copy = newRecord.clone(true, true);
        CustomApprovalLockUtility.enforce(new List<SObject>{ copy }, new Map<Id, SObject>{ copy.Id => oldRecord });
        return copy.hasErrors();
    }
}