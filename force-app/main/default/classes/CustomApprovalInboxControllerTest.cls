/** ──────────────────────────────────────
 * @description Test class for CustomApprovalInboxController.
 *              Covers empty-inbox, user-assigned steps, queue-assigned steps,
 *              TECH_ReadOnly exclusion, and correctness of returned item fields.
 *              One test method per scenario: custom items, custom items with an injected process configuration (object filter, display fields, label fallback),
 *              standard items (injected workitems) and the configuration builders.
 * @author Charles EID
 * @covers CustomApprovalInboxController   90%   [02-12-26]
 * @lastModifiedBy Charles EID   [02-12-26]
 ────────────────────────────────────── */
@IsTest
public with sharing class CustomApprovalInboxControllerTest {

    private static final String PROCESS_NAME     = 'GridAmendment';
    private static final String STEP_DEV_HOC     = 'GridAmendment_HOC';
    private static final String STEP_LABEL_HOC   = 'HOC Approval';
    private static final String STATUS_PENDING   = 'Pending';
    private static final String RELATED_TO_LABEL = 'Test Grid Record';

    private static final String OBJECT_GRID         = 'Grid__c';
    private static final String OBJECT_OPPORTUNITY  = 'Opportunity';
    private static final String AGREEMENT_NAME      = 'Agreement__r.Name';
    private static final String FIELD_STATUS        = 'Status__c';

    private static final String APP_PROCESS_CUSTOM   = 'Custom';
    private static final String APP_PROCESS_STANDARD = 'Standard';

    private static final String RESULT_NOT_NULL  = 'Result should not be null';
    private static final String ITEMS_ONE        = 'Items list should contain one item';

    @TestSetup
    static void setupTestData() {
        GridTestSetupHelper.setupTestData();
    }

    // ─── Helpers ─────────────────────────────────────────────────────────────────
    private static CustomApproval__c buildApproval(Id targetId, String relatedToLabel) {
        return new CustomApproval__c(
            TargetRecordId__c       = String.valueOf(targetId),
            RelatedToLabel__c       = relatedToLabel,
            Status__c               = STATUS_PENDING,
            SubmittedBy__c          = UserInfo.getUserId(),
            ProcessDeveloperName__c = PROCESS_NAME,
            CurrentStepDevName__c   = STEP_DEV_HOC
        );
    }

    private static CustomApprovalStep__c buildStep(Id approvalId, String assignedToId, String assignedToName, Id previousApproverId) {
        return new CustomApprovalStep__c(
            CustomApproval__c         = approvalId,
            StepDeveloperName__c      = STEP_DEV_HOC,
            StepLabel__c              = STEP_LABEL_HOC,
            Status__c                 = STATUS_PENDING,
            IsCurrentStep__c          = true,
            AssignedTo__c             = assignedToId,
            AssignedToName__c         = assignedToName,
            OriginalAssignedTo__c     = assignedToId,
            OriginalAssignedToName__c = assignedToName,
            PreviousApprover__c       = previousApproverId
        );
    }

    // A queue whose only member is the running user (GroupMember is a setup object: inserted in its own context)
    private static Group createQueueWithRunningUser(String name) {
        Group queue = new Group(Name = name, DeveloperName = name, Type = 'Queue');
        insert queue;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new GroupMember(GroupId = queue.Id, UserOrGroupId = UserInfo.getUserId());
        }
        return queue;
    }

    private static ApprovalProcessConfig__mdt buildConfig(String objectType, String displayFields) {
        return new ApprovalProcessConfig__mdt(DeveloperName = PROCESS_NAME, ObjectType__c = objectType, InboxDisplayFields__c = displayFields);
    }

    // A standard workitem assigned to an actor (user or queue) on a target record, built through JSON (ProcessInstance can't be set otherwise)
    private static ProcessInstanceWorkitem buildWorkitem(Id actorId, Id targetId) {
        return (ProcessInstanceWorkitem) JSON.deserialize('{"ActorId":"' + actorId + '","ProcessInstance":{"TargetObjectId":"' + targetId + '"}}', ProcessInstanceWorkitem.class);
    }

    // ─── Custom items ────────────────────────────────────────────────────────────
    // S1: assigned to the user (with a previous approver); S5+: assigned to a queue the user belongs to; TestGrid: assigned to the user but TECH_ReadOnly (excluded)
    @IsTest
    static void testGetItemsToApprove_CustomItems() {
        Grid__c userGrid     = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        Grid__c queueGrid    = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S5_PLUS);
        Grid__c readOnlyGrid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_TEST);
        Group testQueue = createQueueWithRunningUser('InboxCoverageTestQueue');

        List<CustomApproval__c> approvals = new List<CustomApproval__c>{ buildApproval(userGrid.Id, RELATED_TO_LABEL), buildApproval(queueGrid.Id, 'Record B'), buildApproval(readOnlyGrid.Id, 'Record C') };
        approvals[2].TECH_ReadOnly__c = true;
        insert approvals;
        List<CustomApprovalStep__c> steps = new List<CustomApprovalStep__c>{
            buildStep(approvals[0].Id, String.valueOf(UserInfo.getUserId()), UserInfo.getName(), UserInfo.getUserId()),
            buildStep(approvals[1].Id, String.valueOf(testQueue.Id), testQueue.Name, null),
            buildStep(approvals[2].Id, String.valueOf(UserInfo.getUserId()), UserInfo.getName(), null)
        };
        insert steps;

        Test.startTest();

        List<CustomApprovalInboxController.ItemToApprove> allItems = CustomApprovalInboxController.getItemsToApprove('', '', '');
        List<CustomApprovalInboxController.ItemToApprove> customItems = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_CUSTOM, '');
        List<CustomApprovalInboxController.ItemToApprove> queueFilteredItems = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_CUSTOM, testQueue.DeveloperName);

        Test.stopTest();

        Map<String, CustomApprovalInboxController.ItemToApprove> itemByTargetId = new Map<String, CustomApprovalInboxController.ItemToApprove>();
        for (CustomApprovalInboxController.ItemToApprove item : allItems) itemByTargetId.put(item.targetRecordId, item);
        System.assertEquals(2, allItems.size(), 'The user\'s step and the queue\'s step are returned, without a cap; the read-only approval is excluded');
        System.assert(itemByTargetId.containsKey(String.valueOf(queueGrid.Id)), 'Queue-assigned step should be visible to a queue member');
        System.assert(!itemByTargetId.containsKey(String.valueOf(readOnlyGrid.Id)), 'Steps on a TECH_ReadOnly approval should be excluded');

        CustomApprovalInboxController.ItemToApprove item = itemByTargetId.get(String.valueOf(userGrid.Id));
        System.assertEquals(String.valueOf(steps[0].Id), item.stepId, 'stepId should match the step record');
        System.assertEquals(RELATED_TO_LABEL, item.targetRecordName, 'targetRecordName should come from RelatedToLabel__c');
        System.assertNotEquals(null, item.objectLabel, 'objectLabel should be resolved from the target record Id');
        System.assertEquals(STEP_LABEL_HOC, item.stepLabel, 'stepLabel should match the step label');
        System.assert(String.isNotBlank(item.submissionDateFormatted), 'submissionDateFormatted should be set');
        System.assertEquals(UserInfo.getName(), item.previousApproverName, 'previousApproverName should come from PreviousApprover__r.Name');

        System.assertEquals(2, customItems.size(), 'The custom filter keeps both custom items');
        for (CustomApprovalInboxController.ItemToApprove customItem : customItems) System.assertEquals(false, customItem.isStandardApproval, 'Should be a custom approval item');
        System.assertNotEquals(null, queueFilteredItems, RESULT_NOT_NULL);
    }

    // ─── Custom items with an injected process configuration ─────────────────────
    // Object filter (match, no match) with display fields (direct + relationship path), then a configuration without ObjectType__c (object label from the record Id)
    @IsTest
    static void testGetItemsToApprove_ProcessConfiguration() {
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        CustomApproval__c approval = buildApproval(grid.Id, RELATED_TO_LABEL);
        insert approval;
        insert buildStep(approval.Id, String.valueOf(UserInfo.getUserId()), UserInfo.getName(), null);

        Test.startTest();

        CustomApprovalInboxController.testMdtConfigOverride = new Map<String, ApprovalProcessConfig__mdt>{ PROCESS_NAME => buildConfig(OBJECT_GRID, 'Name\nAgreement__r.Name') };
        List<CustomApprovalInboxController.ItemToApprove> gridItems = CustomApprovalInboxController.getItemsToApprove(OBJECT_GRID, APP_PROCESS_CUSTOM, '');
        List<CustomApprovalInboxController.ItemToApprove> opportunityItems = CustomApprovalInboxController.getItemsToApprove(OBJECT_OPPORTUNITY, APP_PROCESS_CUSTOM, '');
        CustomApprovalInboxController.testMdtConfigOverride = new Map<String, ApprovalProcessConfig__mdt>{ PROCESS_NAME => buildConfig(null, null) };
        List<CustomApprovalInboxController.ItemToApprove> noObjectTypeItems = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_CUSTOM, '');

        Test.stopTest();

        System.assertEquals(1, gridItems.size(), 'Grid__c step should pass the object filter');
        System.assertNotEquals(null, gridItems[0].displayFields, 'displayFields should be populated');
        System.assertEquals(2, gridItems[0].displayFields.size(), 'Two display field entries expected');
        System.assertNotEquals(null, gridItems[0].displayFields[0].label, 'Display field label should be resolved');
        System.assertEquals(0, opportunityItems.size(), 'Grid__c step should be excluded when filtering by Opportunity');
        System.assertEquals(1, noObjectTypeItems.size(), ITEMS_ONE);
        System.assertNotEquals(null, noObjectTypeItems[0].objectLabel, 'objectLabel should be resolved via Id-casting fallback');
    }

    // ─── Standard items ──────────────────────────────────────────────────────────
    // No workitem in a test context, then injected workitems: an empty list, a workitem without target (skipped), a workitem assigned to the user, then to a queue the user belongs to
    @IsTest
    static void testGetItemsToApprove_StandardItems() {
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        Group queue = createQueueWithRunningUser('StandardApprovalTestQueue');

        Test.startTest();

        List<CustomApprovalInboxController.ItemToApprove> noPendingItems = CustomApprovalInboxController.getItemsToApprove('', '', '');
        List<CustomApprovalInboxController.ItemToApprove> noWorkitems = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_STANDARD, '');
        CustomApprovalInboxController.testWorkitemsOverride = new List<ProcessInstanceWorkitem>();
        List<CustomApprovalInboxController.ItemToApprove> emptyInjection = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_STANDARD, '');
        // ProcessInstance can't be set through DML: a workitem without it has no TargetObjectId and is skipped
        CustomApprovalInboxController.testWorkitemsOverride = new List<ProcessInstanceWorkitem>{ new ProcessInstanceWorkitem() };
        List<CustomApprovalInboxController.ItemToApprove> noTargetItems = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_STANDARD, '');
        CustomApprovalInboxController.testWorkitemsOverride = new List<ProcessInstanceWorkitem>{ buildWorkitem(UserInfo.getUserId(), grid.Id) };
        List<CustomApprovalInboxController.ItemToApprove> userItems = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_STANDARD, '');
        CustomApprovalInboxController.testWorkitemsOverride = new List<ProcessInstanceWorkitem>{ buildWorkitem(queue.Id, grid.Id) };
        List<CustomApprovalInboxController.ItemToApprove> queueItems = CustomApprovalInboxController.getItemsToApprove('', APP_PROCESS_STANDARD, '');

        Test.stopTest();

        System.assertEquals(0, noPendingItems.size(), 'No custom step nor standard workitem: empty inbox');
        System.assertEquals(0, noWorkitems.size(), 'No standard workitems expected in test environment');
        System.assertEquals(0, emptyInjection.size(), 'Empty workitem override should yield no items');
        System.assertEquals(0, noTargetItems.size(), 'Workitem with null TargetObjectId should be skipped entirely');
        System.assertEquals(1, userItems.size(), ITEMS_ONE);
        System.assertEquals(true, userItems[0].isStandardApproval, 'Item should be flagged as standard approval');
        System.assertEquals(String.valueOf(grid.Id), userItems[0].targetRecordId, 'targetRecordId should be set from TargetObjectId');
        System.assertEquals(1, queueItems.size(), 'A workitem assigned to a queue is visible to its members');
        System.assertEquals(true, queueItems[0].isStandardApproval, 'Item should be flagged as standard approval');
    }

    // ─── Configuration builders (@TestVisible) ───────────────────────────────────
    // The label field (custom or Name fallback) and the extended paths (label field + display fields) of each object type
    @IsTest
    static void testConfigurationBuilders() {
        Map<String, ApprovalProcessConfig__mdt> labelConfigs = new Map<String, ApprovalProcessConfig__mdt>{
            OBJECT_GRID        => new ApprovalProcessConfig__mdt(DeveloperName = 'CfgA', ObjectType__c = OBJECT_GRID, TargetLabelFieldApiName__c = 'CustomName__c'),
            OBJECT_OPPORTUNITY => new ApprovalProcessConfig__mdt(DeveloperName = 'CfgB', ObjectType__c = OBJECT_OPPORTUNITY, TargetLabelFieldApiName__c = null)
        };
        Map<String, ApprovalProcessConfig__mdt> pathConfigs = new Map<String, ApprovalProcessConfig__mdt>{
            OBJECT_GRID => new ApprovalProcessConfig__mdt(DeveloperName = PROCESS_NAME, ObjectType__c = OBJECT_GRID, InboxDisplayFields__c = FIELD_STATUS, TargetLabelFieldApiName__c = AGREEMENT_NAME)
        };

        Test.startTest();

        Map<String, String> labelFieldByObjType = CustomApprovalInboxController.buildLabelFieldByObjType(labelConfigs);
        Map<String, List<String>> pathsByObjType = CustomApprovalInboxController.buildExtendedPathsByObjType(new Set<String>{ OBJECT_GRID }, pathConfigs, new Map<String, String>{ OBJECT_GRID => AGREEMENT_NAME });

        Test.stopTest();

        System.assertEquals('CustomName__c', labelFieldByObjType.get(OBJECT_GRID), 'Custom TargetLabelFieldApiName__c should be used');
        System.assertEquals('Name', labelFieldByObjType.get(OBJECT_OPPORTUNITY), 'Blank TargetLabelFieldApiName__c should fall back to Name');
        System.assertNotEquals(null, pathsByObjType.get(OBJECT_GRID), 'Result should contain Grid__c paths');
        System.assert(pathsByObjType.get(OBJECT_GRID).contains(AGREEMENT_NAME), 'Label field path should be included');
        System.assert(pathsByObjType.get(OBJECT_GRID).contains(FIELD_STATUS), 'Display field path should be included');
    }
}
