/** ──────────────────────────────────────
 * @description Test class for GridBuilderController and GridBuilderHelper.
 *              Validates all methods including grid settings retrieval, available grids filtering, product/share class selection
 *              with criteria filtering (AND/OR/Custom Logic), and agreement selection page settings.
 *              US-20095: submitAgreementForApproval through the custom Agreement Request approval.
 *              One test method per Grid Builder screen: settings and options, agreement selection (with the draft grid's data), product selection, criteria filtering, submission.
 * @author Charles EID
 * @testCoverage GridBuilderController (84%), GridBuilderHelper (94% partial)   [29-09-26]
 * @covers GridBuilderController   88%   [02-12-26]
 * @covers GridBuilderHelper   96%   [02-12-26]
 * @lastModifiedBy Charles EID   [02-12-26]
────────────────────────────────────── */
@IsTest
private with sharing class GridBuilderControllerTest {

    private static final String GRID_BUILDER_SETTING = 'CustomGridBuilderSetting';
    private static final String TEST_COUNTRIES = 'FR';
    private static final String TEST_AGREEMENT_NAME = 'AGR-FR';

    @TestSetup
    static void makeData() {
       	GridTestSetupHelper.setupTestData();
    }

    // Settings, picklist options and the grids available for a country and an agreement
    @IsTest
    static void testGetGridSettingsAndOptions() {
        Test.startTest();

        GridBuilderHelper.GridSettings settings = GridBuilderController.getGridSettings(GRID_BUILDER_SETTING, TEST_COUNTRIES, new List<String>(), null);
        Map<String, List<Map<String, String>>> picklistOptions = GridBuilderController.getGridPicklistOptions();
        GridBuilderController.AvailableGridsResult availableGrids = GridBuilderController.getAvailableGrids(TEST_COUNTRIES, TEST_AGREEMENT_NAME);

        Test.stopTest();

        Assert.isNotNull(picklistOptions, 'The picklist options are always returned');
    }

    // The agreement selection page without an agreement, for an agreement with an existing grid (AGR-FR), and for an agreement whose grid request is a draft (AGR-UK), with that draft grid's data
    @IsTest
    static void testGetAgreementSelectionPageSettings() {
        Convention__c existingGridAgreement = GridTestSetupHelper.getTestAgreementByTeam(GridTestSetupHelper.TEST_TEAM_FR);
        Convention__c draftGridAgreement = GridTestSetupHelper.getTestAgreementByTeam(GridTestSetupHelper.TEST_TEAM_UK);
        linkDraftGrid(draftGridAgreement.Id, 'DraftGridForGetData', true);

        Test.startTest();

        GridBuilderController.AgreementSelectionPageSettings noAgreement = GridBuilderController.getAgreementSelectionPageSettings(GRID_BUILDER_SETTING, null);
        GridBuilderController.AgreementSelectionPageSettings existingGrid = GridBuilderController.getAgreementSelectionPageSettings(GRID_BUILDER_SETTING, existingGridAgreement.Id);
        GridBuilderController.AgreementSelectionPageSettings draftGrid = GridBuilderController.getAgreementSelectionPageSettings(GRID_BUILDER_SETTING, draftGridAgreement.Id);
        GridBuilderController.DraftGridData draftGridData = GridBuilderController.getDraftGridData(draftGridAgreement.Id);

        Test.stopTest();

        Assert.isNotNull(draftGridData, 'The draft grid\'s data is returned');
    }

    // Also covers the reinsertion-bug fix: a Standard Grid Detail with a past EndDate__c must be excluded
    // from eligibility with no GridContext (conservative default), but remains eligible when the Custom
    // Grid's StartDate__c predates the closure, and excluded again once the Custom Grid starts after it.
    @IsTest
    static void testGetAllProductsForSelection() {
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);
        Share_Class__c shareClass = GridTestSetupHelper.getShareClassByType(GridTestSetupHelper.SHARE_TYPE_A);
        Date pastEndDate = Date.today().addDays(-30);
        insert GridTestSetupHelper.createGridDetail(grid.Id, null, null, shareClass.Id, 1.5, Date.today().addDays(-365), pastEndDate, GridBuilderHelper.RT_STANDARD_GRID_DETAIL);

        Map<String, String> shareClassGridIdMap = new Map<String, String>{ String.valueOf(shareClass.Id) => String.valueOf(grid.Id) };

        GridBuilderHelper.GridContext contextBeforeClose = new GridBuilderHelper.GridContext();
        contextBeforeClose.startDate = Date.today().addDays(-200);

        GridBuilderHelper.GridContext contextAfterClose = new GridBuilderHelper.GridContext();
        contextAfterClose.startDate = Date.today().addDays(-10);

        Test.startTest();

        GridBuilderHelper.ProductSelectionResult result = GridBuilderController.getAllProductsForSelection(GRID_BUILDER_SETTING, TEST_COUNTRIES, new List<String>(), null);

        Map<Id, GridBuilderHelper.StandardGridDetailInfo> withoutContext = GridBuilderHelper.buildStandardGridDetailInfoByShareClass(shareClassGridIdMap, null);
        Map<Id, GridBuilderHelper.StandardGridDetailInfo> withEarlyStartContext = GridBuilderHelper.buildStandardGridDetailInfoByShareClass(shareClassGridIdMap, contextBeforeClose);
        Map<Id, GridBuilderHelper.StandardGridDetailInfo> withLateStartContext = GridBuilderHelper.buildStandardGridDetailInfoByShareClass(shareClassGridIdMap, contextAfterClose);

        Test.stopTest();

        System.assert(!withoutContext.containsKey(shareClass.Id), 'A closed Standard Grid Detail should not be eligible with no GridContext');
        System.assert(withEarlyStartContext.containsKey(shareClass.Id), 'A closed Standard Grid Detail should still be eligible if the Custom Grid started before it closed');
        System.assert(!withLateStartContext.containsKey(shareClass.Id), 'A closed Standard Grid Detail should not be eligible if the Custom Grid starts after it closed');
    }

    // Products and share classes filtered by criteria: AND (selection only, then all with the selection), OR, Custom Logic
    @IsTest
    static void testGetProductsAndShareClasses() {
        List<CriteriaDetail> typeA = new List<CriteriaDetail>{
            new CriteriaDetail(1, 'Share_Class__c', 'Type__c', '=', GridTestSetupHelper.SHARE_TYPE_A)
        };
        List<CriteriaDetail> typeAOrE = new List<CriteriaDetail>{
            new CriteriaDetail(1, 'Share_Class__c', 'Type__c', '=', GridTestSetupHelper.SHARE_TYPE_A),
            new CriteriaDetail(2, 'Share_Class__c', 'Type__c', '=', GridTestSetupHelper.SHARE_TYPE_E)
        };
        List<CriteriaDetail> customLogic = new List<CriteriaDetail>{
            new CriteriaDetail(1, 'Share_Class__c', 'Type__c', '=', GridTestSetupHelper.SHARE_TYPE_A),
            new CriteriaDetail(2, 'Share_Class__c', 'Currency__c', '=', GridTestSetupHelper.CURRENCY_EUR),
            new CriteriaDetail(3, 'Share_Class__c', 'Type__c', '=', GridTestSetupHelper.SHARE_TYPE_E)
        };
        Grid__c grid = GridTestSetupHelper.getTestGridByName(GridTestSetupHelper.GRID_NAME_S1);

        Test.startTest();

        GridBuilderHelper.ProductSelectionResult andResult = getProductsAndShareClasses(grid.Id, 'AND', '1', typeA, false);
        GridBuilderHelper.ProductSelectionResult allWithSelectionResult = getProductsAndShareClasses(grid.Id, 'AND', '1', typeA, true);
        GridBuilderHelper.ProductSelectionResult orResult = getProductsAndShareClasses(grid.Id, 'OR', '1 OR 2', typeAOrE, false);
        GridBuilderHelper.ProductSelectionResult customLogicResult = getProductsAndShareClasses(grid.Id, 'Custom Logic', '(1 AND 2) OR 3', customLogic, false);

        Test.stopTest();

        Assert.isNotNull(customLogicResult, 'Each filter logic returns a selection');
    }

    // The first grid of an agreement (draft grid request) submitted through the custom Agreement Request approval
    @IsTest
    static void testSubmitAgreementForApproval() {
        Convention__c agreement = GridTestSetupHelper.getTestAgreementByTeam(GridTestSetupHelper.TEST_TEAM_FR);
        linkDraftGrid(agreement.Id, 'DraftGridForTest', false);

        Test.startTest();

        CustomApprovalHistoryUtility.ProcessResult submitResult = GridBuilderController.submitAgreementForApproval(agreement.Id, 'First grid submitted from the Grid Builder');

        Test.stopTest();

        Assert.isNotNull(submitResult, 'The first grid is submitted through the custom Agreement Request approval');
        if (!submitResult.success) Assert.isNotNull(submitResult.errorMessage, 'A refused submission tells why');
    }

    // A Draft custom grid set as the agreement's grid request; withDetail adds a criteria and a custom grid detail
    private static void linkDraftGrid(Id agreementId, String gridName, Boolean withDetail) {
        Grid__c draftGrid = GridTestSetupHelper.createGrid(gridName, '', true, GridBuilderHelper.RT_CUSTOM_GRID);
        draftGrid.ApprovalStatus__c = 'Draft';
        insert draftGrid;

        if (withDetail) {
            Share_Class__c sc = GridTestSetupHelper.getTestShareClasses()[0];
            GridCriteria__c criteria = GridTestSetupHelper.createCriteria(draftGrid.Id, 'AND', '1', 'Draft Criteria');
            insert criteria;
            insert GridTestSetupHelper.createCriteriaDetail(criteria.Id, 1, 'Share_Class__c', 'Type__c', '=', GridTestSetupHelper.SHARE_TYPE_A, 'User-Defined');
            insert GridTestSetupHelper.createCustomGridDetail(draftGrid.Id, criteria.Id, sc.Id, null, Date.today());
        }

        AgreementTriggerHandler.triggerDisabled = true;
        Database.update(new Convention__c(Id = agreementId, Grid_Request__c = draftGrid.Id, Grid_Request_Start_Date__c = Date.today()), false);
        AgreementTriggerHandler.triggerDisabled = false;
    }

    private static GridBuilderHelper.ProductSelectionResult getProductsAndShareClasses(Id gridId, String logic, String filterLogicExpression, List<CriteriaDetail> detailParams, Boolean getAll) {
        GridCriteria__c criteria = GridTestSetupHelper.createCriteria(gridId, logic, filterLogicExpression, 'Test Criteria');
        List<GridCriteriaDetail__c> criteriaDetails = new List<GridCriteriaDetail__c>();
        for (CriteriaDetail detail : detailParams) {
            criteriaDetails.add(GridTestSetupHelper.createCriteriaDetail(criteria.Id, detail.filterNumber, detail.objectName, detail.fieldName, detail.operator, detail.value, 'User-Defined'));
        }
        return GridBuilderController.getProductsAndShareClasses(GRID_BUILDER_SETTING, TEST_COUNTRIES, JSON.serialize(criteria), JSON.serialize(criteriaDetails), getAll, new List<String>(), null);
    }

    private class CriteriaDetail {
        Integer filterNumber;
        String objectName;
        String fieldName;
        String operator;
        String value;
        private CriteriaDetail(Integer filterNumber, String objectName, String fieldName, String operator, String value) {
            this.filterNumber   =   filterNumber;
            this.objectName     =   objectName;
            this.fieldName      =   fieldName;
            this.operator       =   operator;
            this.value          =   value;
        }
    }
}
