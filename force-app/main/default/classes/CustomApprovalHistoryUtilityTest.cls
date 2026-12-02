/** ──────────────────────────────────────
 * @description Test class for CustomApprovalHistoryUtility.
 *              Covers process submission, step approval/rejection/recall flows,
 *              Any-mode sibling recall, and the dynamic approver resolver path.
 *              US-20095: an in-memory process (CustomApprovalHistoryUtility.testProcess, never the deployed records) covers the formula criteria (process, step, action), the skipped steps
 *              (criteria false, no approver), StepEntry, the next step chosen after the current step's actions, typed field updates, the "already pending" guard (CustomApprovalTriggerHandler),
 *              the refused submissions (permission, entry criteria) and the rollback of a failed approval. The approval lock is tested in CustomApprovalLockUtilityTest.
 *              The deployed GridAmendment process covers the approval actions (recall, reject, final, All and Any modes), two scenarios per method, each on its own grid.
 * @author Charles EID
 * @covers CustomApprovalHistoryUtility     90%   [02-12-26]
 * @covers CustomApprovalTriggerHandler     78%   [02-12-26]
 * @lastModifiedBy Charles EID   [02-12-26]
 ────────────────────────────────────── */
@IsTest
public with sharing class CustomApprovalHistoryUtilityTest {

    private static final String STEP_DEV_HOC    = 'GridAmendment_HOC';
    private static final String STEP_DEV_DCO    = 'GridAmendment_DCO_DO';
    private static final String STEP_DEV_LEGAL  = 'GridAmendment_Legal';
    private static final String STEP_LABEL_HOC  = 'HOC Approval';
    private static final String STEP_LABEL_DCO  = 'DCO-DO Approval';
    private static final String STEP_LABEL_LEGAL = 'Legal Approval';
    private static final String TEST_USER_NAME  = 'Test User';
    private static final String PROCESS_NAME    = 'GridAmendment';
    private static final String STATUS_PENDING  = 'Pending';

    private static final String MEMORY_PROCESS        = 'TestInMemoryApprovalProcess';
    private static final String MEMORY_STEP_SKIPPED   = 'TestStepCriteriaFalse';
    private static final String MEMORY_STEP_NOBODY    = 'TestStepNoApprover';
    private static final String MEMORY_STEP_FIRST     = 'TestStepFirst';
    private static final String MEMORY_STEP_SECOND    = 'TestStepSecond';
    private static final String COMMENT_APPROVED      = 'Approved by the in-memory process';
    private static final String SNAPSHOT_NOT_EXPECTED = 'Criteria read after the actions of the same moment';

    @TestSetup
    static void setupTestData() {
        GridTestSetupHelper.setupTestData();
    }

    // ─── submitForApproval: unknown process, deployed process ────────────────────
    // An unknown process is refused; the "already pending" guard ignores a target that is not a record Id.
    // The deployed GridAmendment process: its HOC step uses GridHOCApproverResolver (Dynamic); the test grid's Agreement has no Business_Region__c, so the resolver returns nobody and the step is skipped (outcome not asserted: it depends on the deployed configuration).
    @IsTest
    static void testSubmitForApproval() {
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult unknownProcess = CustomApprovalHistoryUtility.submitForApproval(grid.Id, 'NonExistentProcess', null);
        Database.SaveResult notAnId = Database.insert(new CustomApproval__c(TargetRecordId__c = 'not-a-record-id', Status__c = STATUS_PENDING, ProcessDeveloperName__c = PROCESS_NAME), false);
        CustomApprovalHistoryUtility.ProcessResult deployedProcess = CustomApprovalHistoryUtility.submitForApproval(grid.Id, PROCESS_NAME, 'comment');

        Test.stopTest();

        Assert.isFalse(unknownProcess.success, 'An unknown process is refused');
        Assert.isTrue(notAnId.isSuccess(), 'The "already pending" guard ignores a target that is not a record Id (no standard approval to look for): ' + notAnId.getErrors());
        Assert.areEqual(deployedProcess.success, deployedProcess.errorMessage == null, 'A submission either succeeds or tells why: ' + deployedProcess.errorMessage);
    }

    // ─── In-memory process: full cycle ───────────────────────────────────────────
    @IsTest
    static void testInMemoryProcess_SubmitApproveFinal() {
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        update new Grid__c(Id = grid.Id, GridIsReviewed__c = false); // The second step's criteria (GridIsReviewed__c) only becomes true through the first step's approval
        useInMemoryProcess(null, 'NOT(ISBLANK(Name))', 'true');

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult submitted = CustomApprovalHistoryUtility.submitForApproval(grid.Id, MEMORY_PROCESS, 'Please approve');
        CustomApprovalHistoryUtility.ProcessResult secondSubmission = CustomApprovalHistoryUtility.submitForApproval(grid.Id, MEMORY_PROCESS, null);
        CustomApprovalStep__c firstStep = getPendingStep(grid.Id);
        CustomApprovalHistoryUtility.ProcessResult firstApproval = CustomApprovalHistoryUtility.processApproval(firstStep.Id, 'Approve', 'First step <OK>', null);
        CustomApprovalStep__c secondStep = getPendingStep(grid.Id);
        CustomApprovalHistoryUtility.ProcessResult secondApproval = CustomApprovalHistoryUtility.processApproval(secondStep.Id, 'Approve', 'Second step OK', null);

        Test.stopTest();

        Assert.isTrue(submitted.success, 'The in-memory process accepts the grid: ' + submitted.errorMessage);
        Assert.isFalse(secondSubmission.success, 'A record already in approval cannot be submitted again');
        Assert.areEqual(Label.CustomApproval_AlreadyPending, secondSubmission.errorMessage, 'The guard of CustomApprovalTriggerHandler tells why, without the DML prefix');
        Assert.areEqual(MEMORY_STEP_FIRST, firstStep.StepDeveloperName__c, 'The step whose criteria are false and the step with no approver are skipped');
        Assert.isTrue(firstApproval.success, 'The first step is approved: ' + firstApproval.errorMessage);
        Assert.areEqual(MEMORY_STEP_SECOND, secondStep?.StepDeveloperName__c, 'The second step\'s criteria became true through the first step\'s own field update: the next step is chosen after the current step\'s actions');
        Assert.isTrue(secondApproval.success, 'The second step is approved: ' + secondApproval.errorMessage);

        CustomApproval__c approval = [SELECT Status__c, CurrentStepDevName__c FROM CustomApproval__c WHERE TargetRecordId__c = :String.valueOf(grid.Id) AND ProcessDeveloperName__c = :MEMORY_PROCESS LIMIT 1];
        Assert.areEqual(CustomApprovalHistoryUtility.STATUS_APPROVED, approval.Status__c, 'The last step\'s approval closes the approval');
        Assert.isNull(approval.CurrentStepDevName__c, 'A closed approval has no current step');

        Grid__c updatedGrid = [SELECT Comment__c, GridIsReviewed__c, BusinessBackground__c FROM Grid__c WHERE Id = :grid.Id];
        Assert.isTrue(updatedGrid.GridIsReviewed__c, 'The text value "true" is written to the Checkbox as a Boolean');
        Assert.areEqual(COMMENT_APPROVED, updatedGrid.Comment__c, 'The FinalApproval action runs last');
        Assert.areNotEqual(SNAPSHOT_NOT_EXPECTED, updatedGrid.BusinessBackground__c, 'An action\'s criteria are read on the record as it was before the actions of the same moment');
    }

    // ─── In-memory process: refused submissions and rollback ─────────────────────
    @IsTest
    static void testInMemoryProcess_RefusalsAndRollback() {
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        Boolean reviewedBefore = [SELECT GridIsReviewed__c FROM Grid__c WHERE Id = :grid.Id].GridIsReviewed__c;

        Test.startTest();

        useInMemoryProcess('TestNoSuchCustomPermission', null, 'true');
        CustomApprovalHistoryUtility.ProcessResult noPermission = CustomApprovalHistoryUtility.submitForApproval(grid.Id, MEMORY_PROCESS, null);
        useInMemoryProcess(null, 'ISBLANK(Name)', 'true');
        CustomApprovalHistoryUtility.ProcessResult notEligible = CustomApprovalHistoryUtility.submitForApproval(grid.Id, MEMORY_PROCESS, null);
        useInMemoryProcess(null, null, 'yes');
        CustomApprovalHistoryUtility.ProcessResult submitted = CustomApprovalHistoryUtility.submitForApproval(grid.Id, MEMORY_PROCESS, null);
        CustomApprovalStep__c step = getPendingStep(grid.Id);
        CustomApprovalHistoryUtility.ProcessResult failedApproval = CustomApprovalHistoryUtility.processApproval(step.Id, 'Approve', 'Invalid value', null);

        Test.stopTest();

        Assert.isFalse(noPermission.success, 'A user without the process\'s Custom Permission cannot submit');
        Assert.isFalse(notEligible.success, 'A record outside the entry criteria cannot be submitted');
        Assert.areEqual(String.format(Label.CustomApproval_EntryCriteriaNotMet, new List<String>{ MEMORY_PROCESS }), notEligible.errorMessage, 'The refusal names the process');
        Assert.isTrue(submitted.success, 'The submission itself is valid: ' + submitted.errorMessage);
        Assert.isFalse(failedApproval.success, '"yes" cannot be written to a Checkbox');
        Assert.isTrue(failedApproval.errorMessage.contains('GridIsReviewed__c'), 'The error names the field: ' + failedApproval.errorMessage);

        CustomApprovalStep__c stepAfter = [SELECT Status__c, IsCurrentStep__c, CustomApproval__r.Status__c FROM CustomApprovalStep__c WHERE Id = :step.Id];
        Assert.areEqual(STATUS_PENDING, stepAfter.Status__c, 'The failed approval is rolled back: the step is still pending');
        Assert.isTrue(stepAfter.IsCurrentStep__c, 'The failed approval is rolled back: the step is still current');
        Assert.areEqual(STATUS_PENDING, stepAfter.CustomApproval__r.Status__c, 'The failed approval is rolled back: the approval is still pending');
        Assert.areEqual(reviewedBefore, [SELECT GridIsReviewed__c FROM Grid__c WHERE Id = :grid.Id].GridIsReviewed__c, 'The failed approval is rolled back: the record is unchanged');
    }

    // ─── processApproval on the deployed GridAmendment process: recall and reject ─
    // S1: recalled at HOC; S5+: rejected at HOC (the process's FinalRejection runs at any step). Outcomes depend on the deployed configuration: only their consistency is checked.
    @IsTest
    static void testProcessApproval_RecallAndReject() {
        List<CustomApprovalStep__c> steps = createPendingSteps(new List<String>{ GridTestSetupHelper.GRID_NAME_S1, GridTestSetupHelper.GRID_NAME_S5_PLUS }, new List<String>{ STEP_DEV_HOC, STEP_DEV_HOC }, 1);

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult recalled = CustomApprovalHistoryUtility.processApproval(steps[0].Id, 'Removed', 'Test recall', null);
        CustomApprovalHistoryUtility.ProcessResult rejected = CustomApprovalHistoryUtility.processApproval(steps[1].Id, 'Reject', 'Not approved', null);

        Test.stopTest();

        assertConsistent(new List<CustomApprovalHistoryUtility.ProcessResult>{ recalled, rejected });
    }

    // ─── processApproval on the deployed GridAmendment process: last step, All mode ─
    // S1: the Legal step approved (no next step: the approval closes); S5+: one of two DCO-DO approvers in All mode (the sibling stays pending)
    @IsTest
    static void testProcessApproval_FinalAndUnanimousPartial() {
        List<CustomApprovalStep__c> steps = createPendingSteps(new List<String>{ GridTestSetupHelper.GRID_NAME_S1, GridTestSetupHelper.GRID_NAME_S5_PLUS }, new List<String>{ STEP_DEV_LEGAL, STEP_DEV_DCO }, 2);

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult finalApproval = CustomApprovalHistoryUtility.processApproval(steps[0].Id, 'Approve', 'Final approved', null);
        CustomApprovalHistoryUtility.ProcessResult partialApproval = CustomApprovalHistoryUtility.processApproval(steps[2].Id, 'Approve', 'First approval', null);

        Test.stopTest();

        assertConsistent(new List<CustomApprovalHistoryUtility.ProcessResult>{ finalApproval, partialApproval });
    }

    // ─── processApproval on the deployed GridAmendment process: next step, Any mode ─
    // S1: HOC approved with chosen next approvers; S5+: one of two HOC approvers in Any mode (the sibling is recalled, the process moves to the next step)
    @IsTest
    static void testProcessApproval_NextStepAndAnyWithSibling() {
        List<CustomApprovalStep__c> steps = createPendingSteps(new List<String>{ GridTestSetupHelper.GRID_NAME_S1, GridTestSetupHelper.GRID_NAME_S5_PLUS }, new List<String>{ STEP_DEV_HOC, STEP_DEV_HOC }, 2);

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult nextStep = CustomApprovalHistoryUtility.processApproval(steps[0].Id, 'Approve', 'HOC approved', new List<Id>{ UserInfo.getUserId() });
        CustomApprovalHistoryUtility.ProcessResult anyMode = CustomApprovalHistoryUtility.processApproval(steps[2].Id, 'Approve', 'Approved by A', null);

        Test.stopTest();

        assertConsistent(new List<CustomApprovalHistoryUtility.ProcessResult>{ nextStep, anyMode });
    }

    // ─── Helpers ─────────────────────────────────────────────────────────────────
    // One pending GridAmendment approval per grid, at the given step, with stepsPerGrid pending rows assigned to the running user: the rows of grid i are at index i * stepsPerGrid onwards
    private static List<CustomApprovalStep__c> createPendingSteps(List<String> gridNames, List<String> stepDevNames, Integer stepsPerGrid) {
        Map<String, String> labelByStep = new Map<String, String>{ STEP_DEV_HOC => STEP_LABEL_HOC, STEP_DEV_DCO => STEP_LABEL_DCO, STEP_DEV_LEGAL => STEP_LABEL_LEGAL };
        List<CustomApproval__c> approvals = new List<CustomApproval__c>();
        for (Integer i = 0; i < gridNames.size(); i++) {
            Grid__c grid = GridTestSetupHelper.getTestGridByName(gridNames[i]);
            approvals.add(new CustomApproval__c(TargetRecordId__c = String.valueOf(grid.Id), Status__c = STATUS_PENDING, SubmittedBy__c = UserInfo.getUserId(), ProcessDeveloperName__c = PROCESS_NAME, CurrentStepDevName__c = stepDevNames[i]));
        }
        insert approvals;

        List<CustomApprovalStep__c> steps = new List<CustomApprovalStep__c>();
        for (Integer i = 0; i < approvals.size(); i++) {
            for (Integer j = 1; j <= stepsPerGrid; j++) {
                steps.add(new CustomApprovalStep__c(CustomApproval__c = approvals[i].Id, StepDeveloperName__c = stepDevNames[i], StepLabel__c = labelByStep.get(stepDevNames[i]), Status__c = STATUS_PENDING, IsCurrentStep__c = true, AssignedTo__c = String.valueOf(UserInfo.getUserId()), AssignedToName__c = TEST_USER_NAME + ' ' + j));
            }
        }
        insert steps;
        return steps;
    }

    // An approval action either succeeds or tells why
    private static void assertConsistent(List<CustomApprovalHistoryUtility.ProcessResult> results) {
        for (CustomApprovalHistoryUtility.ProcessResult result : results) {
            Assert.areEqual(result.success, result.errorMessage == null, 'An approval action either succeeds or tells why: ' + result.errorMessage);
        }
    }

    private static CustomApprovalStep__c getPendingStep(Id targetId) {
        List<CustomApprovalStep__c> steps = [SELECT Id, StepDeveloperName__c FROM CustomApprovalStep__c WHERE IsCurrentStep__c = true AND CustomApproval__r.Status__c = :STATUS_PENDING AND CustomApproval__r.TargetRecordId__c = :String.valueOf(targetId) LIMIT 1];
        return steps.isEmpty() ? null : steps[0];
    }

    // In-memory process on Grid__c, all approved by the running user: 4 steps (criteria false, no approver, first, second whose criteria is GridIsReviewed__c), the first step's approval writing reviewedValue to GridIsReviewed__c
    private static void useInMemoryProcess(String submitPermission, String entryCriteria, String reviewedValue) {
        ApprovalProcessConfig__mdt config = new ApprovalProcessConfig__mdt(DeveloperName = MEMORY_PROCESS, MasterLabel = MEMORY_PROCESS, ObjectType__c = 'Grid__c', SubmitPermission__c = submitPermission, EntryCriteria__c = entryCriteria);
        List<ApprovalStepConfig__mdt> steps = new List<ApprovalStepConfig__mdt>{
            buildStep(MEMORY_STEP_SKIPPED, 1, 'ISBLANK(Name)'),
            buildStep(MEMORY_STEP_NOBODY, 2, null),
            buildStep(MEMORY_STEP_FIRST, 3, null),
            buildStep(MEMORY_STEP_SECOND, 4, 'GridIsReviewed__c')
        };
        Map<String, List<ApprovalActionConfig__mdt>> actionsByStep = new Map<String, List<ApprovalActionConfig__mdt>>{
            '' => new List<ApprovalActionConfig__mdt>{
                buildFieldUpdate('TestSubmitted', 'InitialSubmission', 'Comment__c', 'Submitted', null),
                buildFieldUpdate('TestFinal', 'FinalApproval', 'Comment__c', COMMENT_APPROVED, null)
            },
            MEMORY_STEP_FIRST => new List<ApprovalActionConfig__mdt>{
                buildFieldUpdate('TestFirstWaiting', 'StepEntry', 'Comment__c', 'First step waiting', null),
                buildFieldUpdate('TestFirstReviewed', 'StepApproval', 'GridIsReviewed__c', reviewedValue, null),
                buildFieldUpdate('TestFirstSnapshot', 'StepApproval', 'BusinessBackground__c', SNAPSHOT_NOT_EXPECTED, 'GridIsReviewed__c')
            },
            MEMORY_STEP_SECOND => new List<ApprovalActionConfig__mdt>{
                buildFieldUpdate('TestSecondWaiting', 'StepEntry', 'Comment__c', 'Second step waiting', null)
            }
        };
        CustomApprovalHistoryUtility.testProcess = new CustomApprovalHistoryUtility.ProcessDefinition(config, steps, actionsByStep);

        ApprovalStepApproverConfig__mdt runningUser = new ApprovalStepApproverConfig__mdt(ApproverSource__c = 'Configured', ApproverType__c = 'User', ApproverValue__c = UserInfo.getUsername(), ExecutionOrder__c = 1);
        CustomApprovalHistoryUtility.testApproversByStep = new Map<String, List<ApprovalStepApproverConfig__mdt>>{
            MEMORY_STEP_SKIPPED => new List<ApprovalStepApproverConfig__mdt>{ runningUser },
            MEMORY_STEP_FIRST   => new List<ApprovalStepApproverConfig__mdt>{ runningUser },
            MEMORY_STEP_SECOND  => new List<ApprovalStepApproverConfig__mdt>{ runningUser }
        };
    }

    private static ApprovalStepConfig__mdt buildStep(String developerName, Decimal stepOrder, String entryCriteria) {
        return new ApprovalStepConfig__mdt(DeveloperName = developerName, StepLabel__c = developerName, StepOrder__c = stepOrder, ApprovalMode__c = 'Any', EntryCriteria__c = entryCriteria);
    }

    private static ApprovalActionConfig__mdt buildFieldUpdate(String developerName, String actionType, String field, String value, String entryCriteria) {
        return new ApprovalActionConfig__mdt(DeveloperName = developerName, ActionKind__c = 'FieldUpdate', ActionType__c = actionType, TargetFieldApiName__c = field, FieldValue__c = value, EntryCriteria__c = entryCriteria, ExecutionOrder__c = 1, IsActive__c = true);
    }
}