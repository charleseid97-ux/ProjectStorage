/** ──────────────────────────────────────
 * @description Test class for CustomApprovalHistoryController.
 *              Covers approval history retrieval, user and queue-based permission
 *              checks, process submission delegation, and approval/recall actions.
 *              US-20095: lookup mode (read-only lines of the looked-up record, "Go to" data, invalid lookup field).
 *              One test method per @AuraEnabled method; each pending approval targets its own grid (one pending approval per record).
 * @author Charles EID
 * @covers CustomApprovalHistoryController   92%   [02-12-26]
 * @lastModifiedBy Charles EID   [02-12-26]
 ────────────────────────────────────── */
@IsTest
public with sharing class CustomApprovalHistoryControllerTest {

    private static final String PROCESS_NAME    = 'GridAmendment';

    private static final String STATUS_PENDING  = 'Pending';
    private static final String STATUS_APPROVED  = 'Approved';

    private static final String STEPLABEL_HOCAPPROVAL  = 'HOC Approval';
    private static final String GRIDAMENDMENT_HOC = 'GridAmendment_HOC';

    private static final String RESULT_NOT_NULL = 'Result should not be null';
    private static final String ERROR_MSG_SET = 'Error message should be set';

    @TestSetup
    static void setupTestData() {
        GridTestSetupHelper.setupTestData();
    }

    private static CustomApproval__c buildApproval(Id gridId, String status) {
        return new CustomApproval__c(
            TargetRecordId__c       = String.valueOf(gridId),
            Status__c               = status,
            SubmittedBy__c          = UserInfo.getUserId(),
            ProcessDeveloperName__c = PROCESS_NAME,
            CurrentStepDevName__c   = status == STATUS_PENDING ? GRIDAMENDMENT_HOC : null
        );
    }

    // A step of the HOC level assigned to a user or a queue
    private static CustomApprovalStep__c buildStep(Id approvalId, String status, Id assignedToId, String assignedToName) {
        return new CustomApprovalStep__c(
            CustomApproval__c         = approvalId,
            StepDeveloperName__c      = GRIDAMENDMENT_HOC,
            StepLabel__c              = STEPLABEL_HOCAPPROVAL,
            Status__c                 = status,
            IsCurrentStep__c          = status == STATUS_PENDING,
            AssignedTo__c             = String.valueOf(assignedToId),
            AssignedToName__c         = assignedToName,
            OriginalAssignedTo__c     = String.valueOf(assignedToId),
            OriginalAssignedToName__c = assignedToName,
            ActualApprover__c         = status == STATUS_APPROVED ? UserInfo.getUserId() : null,
            ActionDate__c             = status == STATUS_APPROVED ? System.now() : null
        );
    }

    // ─── getApprovalHistory ──────────────────────────────────────────────────────
    // S1: pending, assigned to the user; S5+: pending, assigned to a queue the user belongs to; TestGrid: approved. Lookup mode: the S1 agreement shows its grid's lines read-only; the UK agreement, read without a lookup field, has no approval of its own.
    @IsTest
    static void testGetApprovalHistory() {
        Grid__c userGrid     = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        Grid__c queueGrid    = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S5_PLUS);
        Grid__c approvedGrid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_TEST);
        Convention__c lookupAgreement   = [SELECT Id, Grid__c FROM Convention__c WHERE Grid__c = :userGrid.Id LIMIT 1];
        Convention__c noApprovalAgreement = [SELECT Id FROM Convention__c WHERE Grid__c = :queueGrid.Id LIMIT 1];

        Group testQueue = new Group(Name = 'Test Approval Queue', Type = 'Queue');
        insert testQueue;
        // GroupMember is a setup object — must be in a separate DML transaction from custom objects
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new GroupMember(GroupId = testQueue.Id, UserOrGroupId = UserInfo.getUserId());
        }

        List<CustomApproval__c> approvals = new List<CustomApproval__c>{ buildApproval(userGrid.Id, STATUS_PENDING), buildApproval(queueGrid.Id, STATUS_PENDING), buildApproval(approvedGrid.Id, STATUS_APPROVED) };
        insert approvals;
        insert new List<CustomApprovalStep__c>{
            buildStep(approvals[0].Id, STATUS_PENDING, UserInfo.getUserId(), UserInfo.getName()),
            buildStep(approvals[1].Id, STATUS_PENDING, testQueue.Id, testQueue.Name),
            buildStep(approvals[2].Id, STATUS_APPROVED, UserInfo.getUserId(), UserInfo.getName())
        };

        Test.startTest();

        CustomApprovalHistoryController.ApprovalHistoryResult nullResult = CustomApprovalHistoryController.getApprovalHistory(null, null);
        CustomApprovalHistoryController.ApprovalHistoryResult noApprovalResult = CustomApprovalHistoryController.getApprovalHistory(noApprovalAgreement.Id, null);
        CustomApprovalHistoryController.ApprovalHistoryResult userResult = CustomApprovalHistoryController.getApprovalHistory(userGrid.Id, null);
        CustomApprovalHistoryController.ApprovalHistoryResult queueResult = CustomApprovalHistoryController.getApprovalHistory(queueGrid.Id, null);
        CustomApprovalHistoryController.ApprovalHistoryResult approvedResult = CustomApprovalHistoryController.getApprovalHistory(approvedGrid.Id, null);
        CustomApprovalHistoryController.ApprovalHistoryResult lookupResult = CustomApprovalHistoryController.getApprovalHistory(lookupAgreement.Id, 'Grid__c');
        String invalidLookupError;
        try {
            CustomApprovalHistoryController.getApprovalHistory(lookupAgreement.Id, 'Name');
        }
        catch (AuraHandledException e) {
            invalidLookupError = e.getMessage();
        }

        Test.stopTest();

        System.assertNotEquals(null, nullResult, RESULT_NOT_NULL);
        System.assertEquals(0, nullResult.rows.size(), 'Rows should be empty for null recordId');
        System.assertEquals(false, nullResult.canApproveOrReject, 'canApproveOrReject should be false for null recordId');
        System.assertEquals(false, nullResult.canRecall, 'canRecall should be false for null recordId');
        System.assertEquals(null, nullResult.processStatus, 'processStatus should be null for null recordId');

        System.assertEquals(0, noApprovalResult.rows.size(), 'Rows should be empty when no CustomApproval__c exists');
        System.assertEquals(false, noApprovalResult.canApproveOrReject, 'Nothing to approve without an approval');
        System.assertEquals(false, noApprovalResult.canRecall, 'Nothing to recall without an approval');

        System.assertEquals(1, userResult.rows.size(), 'One row for the user-assigned step');
        System.assertEquals(STATUS_PENDING, userResult.processStatus, 'Process status should be Pending');
        System.assertEquals(true, userResult.canApproveOrReject, 'Current user should be able to approve (assigned to self)');
        System.assertEquals(true, userResult.canRecall, 'Submitter should be able to recall');
        System.assertEquals(false, userResult.hasLookupRows, 'No lookup field given: only the record\'s own lines');

        System.assertEquals(1, queueResult.rows.size(), 'One row for the queue-assigned step');
        System.assertEquals(true, queueResult.canApproveOrReject, 'User is a member of the assigned queue — should be able to approve');
        System.assertEquals(true, queueResult.canRecall, 'Submitter should be able to recall the queue-assigned approval');

        System.assertEquals(STATUS_APPROVED, approvedResult.processStatus, 'Process status should be Approved');
        System.assertEquals(false, approvedResult.canApproveOrReject, 'No pending steps — cannot approve');
        System.assertEquals(false, approvedResult.canRecall, 'Approved process cannot be recalled');

        System.assertEquals(userGrid.Id, lookupResult.lookupRecordId, 'The looked-up record is returned for the "Go to" button');
        System.assertEquals(Grid__c.SObjectType.getDescribe().getLabel(), lookupResult.lookupObjectLabel, 'The button names the looked-up object');
        System.assertEquals(true, lookupResult.hasLookupRows, 'The looked-up grid\'s approval lines are listed');
        for (CustomApprovalHistoryController.ApprovalRow row : lookupResult.rows) {
            System.assertEquals(true, row.isFromLookup, 'The agreement has no approval of its own here: every line comes from the grid');
            System.assertEquals(false, row.canApproveOrReject, 'Lines of the looked-up record are read-only');
        }
        System.assertEquals(false, lookupResult.canApproveOrReject, 'Nothing can be approved from the looked-up lines');
        System.assertEquals(false, lookupResult.canRecall, 'Nothing can be recalled from the looked-up lines');
        System.assertNotEquals(null, invalidLookupError, 'A field that is not a lookup is a configuration error');
    }

    // ─── processApproval ────────────────────────────────────────────────────────
    // S1: recall of a pending approval; S5+: approval of a deleted step, with and without next approvers
    @IsTest
    static void testProcessApproval() {
        Grid__c recallGrid  = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        Grid__c deletedGrid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S5_PLUS);
        List<CustomApproval__c> approvals = new List<CustomApproval__c>{ buildApproval(recallGrid.Id, STATUS_PENDING), buildApproval(deletedGrid.Id, STATUS_PENDING) };
        insert approvals;
        List<CustomApprovalStep__c> steps = new List<CustomApprovalStep__c>{
            buildStep(approvals[0].Id, STATUS_PENDING, UserInfo.getUserId(), UserInfo.getName()),
            buildStep(approvals[1].Id, STATUS_PENDING, UserInfo.getUserId(), UserInfo.getName())
        };
        insert steps;
        delete steps[1];

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult recallResult = CustomApprovalHistoryController.processApproval(steps[0].Id, 'Removed', 'Recalled by test', null);
        CustomApprovalHistoryUtility.ProcessResult deletedStepResult = CustomApprovalHistoryController.processApproval(steps[1].Id, 'Approve', null, null);
        CustomApprovalHistoryUtility.ProcessResult nextApproversResult = CustomApprovalHistoryController.processApproval(steps[1].Id, 'Approve', STATUS_APPROVED, new List<Id>{ UserInfo.getUserId() });

        Test.stopTest();

        System.assertEquals(true, recallResult.success, 'Recall should succeed: ' + recallResult.errorMessage);
        System.assertEquals('Recalled', [SELECT Status__c FROM CustomApproval__c WHERE Id = :approvals[0].Id].Status__c, 'Approval status should be Recalled');
        System.assertEquals(false, deletedStepResult.success, 'Should fail for deleted step Id');
        System.assertNotEquals(null, deletedStepResult.errorMessage, ERROR_MSG_SET);
        System.assertEquals(false, nextApproversResult.success, 'Should fail for deleted step Id, even with next approvers');
        System.assertNotEquals(null, nextApproversResult.errorMessage, ERROR_MSG_SET);
    }

    // ─── submitForApproval ──────────────────────────────────────────────────────
    // An unknown process, then the deployed GridAmendment process: the controller delegation and the dynamic resolver path in the utility. The HOC resolver finds no approver for a test grid, so that step is skipped; the outcome depends on the deployed configuration, only its consistency is checked.
    @IsTest
    static void testSubmitForApproval() {
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult invalidResult = CustomApprovalHistoryController.submitForApproval(grid.Id, 'NonExistentProcess', null);
        CustomApprovalHistoryUtility.ProcessResult validResult = CustomApprovalHistoryController.submitForApproval(grid.Id, PROCESS_NAME, null);

        Test.stopTest();

        System.assertEquals(false, invalidResult.success, 'Should fail for unknown process name');
        System.assertNotEquals(null, invalidResult.errorMessage, ERROR_MSG_SET);
        System.assertNotEquals(null, validResult, RESULT_NOT_NULL);
        System.assertEquals(validResult.success, validResult.errorMessage == null, 'A submission either succeeds or tells why: ' + validResult.errorMessage);
    }
}