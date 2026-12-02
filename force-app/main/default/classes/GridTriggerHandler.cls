/** ──────────────────────────────────────
 * @description Trigger handler for Grid__c.
 *              On ApprovalStatus__c changes, mirrors the new status onto the linked Agreement's
 *              Amendment_Approval_Status__c (+ Grid_Request_Approved__c for final approval),
 *              which fires the Agreement trigger → handleTimelineTransitions Branches A/B/C.
 *              Before update: the approval lock (CustomApprovalLockUtility).
 * @author Charles EID
 * @testClass GridLifecycleTest
 * @coverage 92%   [01-12-26]
 * @lastModifiedBy Charles EID   [30-11-26]
────────────────────────────────────── */
public without sharing class GridTriggerHandler implements ITriggerHandler {

    public static Boolean triggerDisabled = false;

    public void BeforeInsert(List<SObject> newItems) {
        syncReviewedFlag((List<Grid__c>) newItems, null);
        if (PAD.canTrigger('syncGridBusinessRegions')) {
            syncAgreementInformation((List<Grid__c>) newItems, null);
        }
    }

    public void BeforeUpdate(Map<Id, SObject> newItems, Map<Id, SObject> oldItems) {
        syncReviewedFlag((List<Grid__c>) newItems.values(), (Map<Id, Grid__c>) oldItems);
        if (PAD.canTrigger('syncGridBusinessRegions')) {
            syncAgreementInformation((List<Grid__c>) newItems.values(), (Map<Id, Grid__c>) oldItems);
        }
        if (PAD.canTrigger('GridApprovalLock') && !GridUtility.isUpdatingGridsFromAgreementTrigger) {
            CustomApprovalLockUtility.enforce(newItems.values(), oldItems);
        }
    }
    public void BeforeDelete(Map<Id, SObject> oldItems) { }

    public void AfterInsert(Map<Id, SObject> newItems) {
        if (PAD.canTrigger('GridAGTCreation')) {
            AgreementGridTimelineUtility.handleGridInsert((List<Grid__c>) newItems.values());
        }
    }

    public void AfterUpdate(Map<Id, SObject> newItems, Map<Id, SObject> oldItems) {
        if (PAD.canTrigger('GridAGTCreation')) {
            AgreementGridTimelineUtility.handleGridUpdate((List<Grid__c>) newItems.values(), (Map<Id, Grid__c>) oldItems);
        }
        if (PAD.canTrigger('GridApprovalTransitions')) {
            syncGridApprovalStatusToAgreement((List<Grid__c>) newItems.values(), (Map<Id, Grid__c>) oldItems);
        }
        GridUtility.syncGridEndDateToDetails((List<Grid__c>) newItems.values(), (Map<Id, Grid__c>) oldItems);
    }

    public void AfterDelete(Map<Id, SObject> oldItems) { }
    public void AfterUndelete(Map<Id, SObject> oldItems) { }

    public Boolean isDisabled() {
        if (PAD.canTrigger('GridTrigger')) {
            return triggerDisabled;
        }
        return true;
    }

    private static void syncGridApprovalStatusToAgreement(List<Grid__c> newGrids, Map<Id, Grid__c> oldGrids) {
        if (GridUtility.isUpdatingGridsFromAgreementTrigger) return; // grid update was driven by the Agreement trigger — skip to avoid SELF_REFERENCE and first-grid false-positive
        Set<Id> pendingGridIds  = new Set<Id>();
        Set<Id> approvedGridIds = new Set<Id>();
        Set<Id> rejectedGridIds = new Set<Id>();
        Set<Id> recalledGridIds = new Set<Id>();

        for (Grid__c grid : newGrids) {
            String oldStatus = oldGrids.get(grid.Id).ApprovalStatus__c;
            String newStatus = grid.ApprovalStatus__c;
            if      (newStatus == GridUtility.GRID_STATUS_PENDING_APPROVAL && oldStatus != GridUtility.GRID_STATUS_PENDING_APPROVAL)    pendingGridIds.add(grid.Id);
            else if (newStatus == GridUtility.GRID_STATUS_APPROVED         && oldStatus != GridUtility.GRID_STATUS_APPROVED)            approvedGridIds.add(grid.Id);
            else if (newStatus == GridUtility.GRID_STATUS_REJECTED         && oldStatus != GridUtility.GRID_STATUS_REJECTED)            rejectedGridIds.add(grid.Id);
            else if (newStatus == GridUtility.GRID_STATUS_DRAFT            && oldStatus == GridUtility.GRID_STATUS_PENDING_APPROVAL)    recalledGridIds.add(grid.Id); //Approval RECALL
        }

        if (pendingGridIds.isEmpty() && approvedGridIds.isEmpty() && rejectedGridIds.isEmpty() && recalledGridIds.isEmpty()) return;

        Set<Id> allGridIds = new Set<Id>();
        allGridIds.addAll(pendingGridIds);
        allGridIds.addAll(approvedGridIds);
        allGridIds.addAll(rejectedGridIds);
        allGridIds.addAll(recalledGridIds);

        List<Convention__c> agreementsToUpdate = new List<Convention__c>();
        for (Convention__c agr : [SELECT Id, Grid_Request__c FROM Convention__c WHERE Grid_Request__c IN :allGridIds]) {
            if      (pendingGridIds.contains(agr.Grid_Request__c))  agreementsToUpdate.add(new Convention__c(Id = agr.Id, Amendment_Approval_Status__c = GridUtility.AGR_AMDMT_APPROVAL_REQUIRED));
            else if (approvedGridIds.contains(agr.Grid_Request__c)) agreementsToUpdate.add(new Convention__c(Id = agr.Id, Amendment_Approval_Status__c = GridUtility.AGR_AMDMT_APPROVED, Grid_Request_Approved__c = true));
            else if (rejectedGridIds.contains(agr.Grid_Request__c)) agreementsToUpdate.add(new Convention__c(Id = agr.Id, Amendment_Approval_Status__c = GridUtility.AGR_AMDMT_APPROVAL_REJECTED));
            else if (recalledGridIds.contains(agr.Grid_Request__c)) agreementsToUpdate.add(new Convention__c(Id = agr.Id, Amendment_Approval_Status__c = GridUtility.AGR_AMDMT_NEED_SUBMISSION));
        }

        if (!agreementsToUpdate.isEmpty()) update agreementsToUpdate;
    }

    private static void syncAgreementInformation(List<Grid__c> newGrids, Map<Id, Grid__c> oldGrids) {
        Set<Id> eligibleGridRtIds = GridBuilderHelper.getEligibleGridRtIds();

        Set<Id> agreementIds = new Set<Id>();
        for (Grid__c grid : newGrids) {
            if (eligibleGridRtIds.contains(grid.RecordTypeId) && grid.Agreement__c != null) {
                agreementIds.add(grid.Agreement__c);
            }
        }
        if (agreementIds.isEmpty()) return;

        Map<Id, Convention__c> agreementsById = new Map<Id, Convention__c>([SELECT Id, TECH_Business_Region__c, TECH_All_concerned_Business_Regions__c, Carmignac_Legal_Entity__c
                                                                            FROM Convention__c
                                                                            WHERE Id IN :agreementIds]);

        for (Grid__c grid : newGrids) {
            if (!eligibleGridRtIds.contains(grid.RecordTypeId) || grid.Agreement__c == null) continue;
            Convention__c agr = agreementsById.get(grid.Agreement__c);
            if (agr == null) continue;
            grid.TECH_BusinessRegion__c              = agr.TECH_Business_Region__c;
            grid.TECH_AllConcernedBusinessRegions__c = agr.TECH_All_concerned_Business_Regions__c;
            grid.TECH_CarmignacLegalEntity__c        = agr.Carmignac_Legal_Entity__c;
        }
    }

    private static void syncReviewedFlag(List<Grid__c> newGrids, Map<Id, Grid__c> oldGrids) {
        for (Grid__c grid : newGrids) {
            Boolean reviewedChanged = oldGrids == null || grid.GridIsReviewed__c != oldGrids.get(grid.Id).GridIsReviewed__c;
            Boolean dateChanged     = oldGrids == null || grid.NextReviewDate__c != oldGrids.get(grid.Id).NextReviewDate__c;

            if (grid.GridIsReviewed__c && reviewedChanged) {
                grid.NextReviewDate__c = null;
            } else if (grid.NextReviewDate__c != null && dateChanged) {
                grid.GridIsReviewed__c = false;
            }
        }
    }
}