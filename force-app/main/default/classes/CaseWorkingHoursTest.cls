/**
 * @description       : Test class for CaseWorkingHours
 * @author            : Mira EID
 * @group             :
 * @last modified on  : 26-11-2026
 * @last modified by  : Mira EID
 * @covers CaseWorkingHours   100%   [30-11-26]
 * @lastModifiedBy Charles EID   [30-11-26]
**/
@isTest
private class CaseWorkingHoursTest {

    // Old and new versions of each Case transition, by scenario
    private static Map<String, Case> oldCases = new Map<String, Case>();
    private static Map<String, Case> newCases = new Map<String, Case>();

    // Runs every transition in one call (in-memory Cases, no DML): status dates, phase durations and On Hold segments of each status
    @isTest
    static void durationCalculation() {
        Datetime weekAgo = System.now().addDays(-7);
        addTransition('newToWip', new Case(Status = 'New', On_Hold__c = false, TECHNewDate__c = weekAgo), 'Work in progress', false);
        addTransition('wipToPreview', new Case(Status = 'Work in progress', On_Hold__c = false, TECHWorkinProgressDate__c = weekAgo), 'Preview', false);
        addTransition('previewToValidated', new Case(Status = 'Preview', On_Hold__c = false, TECHPreviewDate__c = weekAgo), 'Validated', false);
        addTransition('wipToValidated', new Case(Status = 'Work in progress', On_Hold__c = false, TECHWorkinProgressDate__c = weekAgo), 'Validated', false);
        addTransition('holdStart', new Case(Status = 'New', On_Hold__c = false), 'New', true);
        Case onHoldInNew = buildOnHoldCase('New', weekAgo);
        onHoldInNew.TECHNewDate__c = weekAgo;
        addTransition('holdStatusChange', onHoldInNew, 'Work in progress', true);
        Map<String, Schema.SObjectField> holdEndFields = new Map<String, Schema.SObjectField>{'Work in progress' => Case.OnHoldWIPDuration__c, 'Preview' => Case.OnHoldPreviewDuration__c, 'Validated' => Case.OnHoldValidatedDuration__c};
        for (String status : holdEndFields.keySet()) {
            addTransition('holdEnd' + status, buildOnHoldCase(status, weekAgo), status, false);
        }
        addTransition('holdEndWithoutStart', buildOnHoldCase('Work in progress', null), 'Work in progress', false);
        Case caseNotInOldMap = new Case(Id = fakeCaseId(99), Status = 'Validated', On_Hold__c = true);
        List<Case> updatedCases = new List<Case>(newCases.values());
        updatedCases.add(caseNotInOldMap);

        Test.startTest();

        CaseWorkingHours.durationCalculation(updatedCases, new Map<Id, Case>(oldCases.values()));

        Test.stopTest();

        Assert.isNotNull(newCases.get('newToWip').TECHWorkinProgressDate__c, 'Work in progress date should be stamped');
        Assert.isTrue(newCases.get('newToWip').NewtoWorkinProgressDuration__c > 0, 'New to Work in progress duration should be calculated');
        Assert.isNotNull(newCases.get('wipToPreview').TECHPreviewDate__c, 'Preview date should be stamped');
        Assert.isTrue(newCases.get('wipToPreview').WorkinProgresstoPreviewDuration__c > 0, 'Work in progress to Preview duration should be calculated');
        Assert.isNotNull(newCases.get('previewToValidated').ValidationDate__c, 'Validation date should be stamped');
        Assert.isTrue(newCases.get('previewToValidated').PreviewtoValidationDuration__c > 0, 'Preview to Validated duration should be calculated');
        Assert.isTrue(newCases.get('wipToValidated').WorkProgresstoValidationDuration__c > 0, 'Work in progress to Validated duration should be calculated');
        Assert.isNotNull(newCases.get('holdStart').TECH_OnHoldStart__c, 'On Hold start should be stamped');
        Assert.areEqual('New', newCases.get('holdStart').TECH_OnHoldStatus__c, 'On Hold should be tracked for New');
        Case statusChangedOnHold = newCases.get('holdStatusChange');
        Assert.isTrue(statusChangedOnHold.OnHoldNewDuration__c > 0, 'On Hold minutes spent in New should be added');
        Assert.areEqual(statusChangedOnHold.OnHoldNewDuration__c, statusChangedOnHold.OnHoldDuration__c, 'Total On Hold should equal the New On Hold duration');
        Assert.areEqual('Work in progress', statusChangedOnHold.TECH_OnHoldStatus__c, 'On Hold tracking should restart for Work in progress');
        Assert.isTrue(statusChangedOnHold.NewtoWorkinProgressDuration__c < 1, 'New On Hold minutes should be excluded from the New to Work in progress duration');
        for (String status : holdEndFields.keySet()) {
            Case holdEnded = newCases.get('holdEnd' + status);
            Assert.isTrue((Decimal) holdEnded.get(holdEndFields.get(status)) > 0, 'On Hold minutes spent in ' + status + ' should be added');
            Assert.isNull(holdEnded.TECH_OnHoldStart__c, 'On Hold start should be cleared');
            Assert.isNull(holdEnded.TECH_OnHoldStatus__c, 'On Hold status should be cleared');
        }
        Assert.isNull(newCases.get('holdEndWithoutStart').OnHoldDuration__c, 'No On Hold minutes without an On Hold start');
        Assert.isNull(caseNotInOldMap.TECH_OnHoldStart__c, 'A Case missing from the old map should be skipped');
    }

    // Registers a transition: the old Case gets a fake Id, the new one keeps its values with the new Status and On Hold
    private static void addTransition(String scenario, Case oldCase, String newStatus, Boolean newOnHold) {
        oldCase.Id = fakeCaseId(oldCases.size() + 1);
        Case newCase = oldCase.clone(true, true);
        newCase.Status = newStatus;
        newCase.On_Hold__c = newOnHold;
        oldCases.put(scenario, oldCase);
        newCases.put(scenario, newCase);
    }

    // Case On Hold since onHoldStart, tracked for its status
    private static Case buildOnHoldCase(String status, Datetime onHoldStart) {
        return new Case(Status = status, On_Hold__c = true, TECH_OnHoldStart__c = onHoldStart, TECH_OnHoldStatus__c = status);
    }

    // Fake Case Id, the Cases stay in memory
    private static Id fakeCaseId(Integer index) {
        return Id.valueOf(Case.SObjectType.getDescribe().getKeyPrefix() + String.valueOf(index).leftPad(12, '0'));
    }
}