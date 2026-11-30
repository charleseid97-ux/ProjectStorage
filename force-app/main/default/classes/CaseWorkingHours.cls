/**
 * @description       : Calculates Case phase and on-hold durations in business minutes
 * @author            : Mira EID
 * @group             :
 * @last modified on  : 26-11-2026
 * @last modified by  : Mira EID
 * @testClass CaseWorkingHoursTest
 * @coverage 100%   [30-11-26]
 * @lastModifiedBy Charles EID   [30-11-26]
**/
public with sharing class CaseWorkingHours {

    // BusinessHours.diff() returns milliseconds: divide by 60,000 to convert them into minutes
    private static final Long MS_TO_MINUTES = 1000 * 60;
    // Case statuses tracked by the durations
    private static final String STATUS_NEW = 'New';
    private static final String STATUS_WORK_IN_PROGRESS = 'Work in progress';
    private static final String STATUS_PREVIEW = 'Preview';
    private static final String STATUS_VALIDATED = 'Validated';

    // Stamps the status dates, tracks the On Hold segments and calculates the phase durations (business minutes, minus the On Hold minutes of the phase)
    public static void durationCalculation(List<Case> newCases, Map<Id, Case> oldMap) {
        Id bhId = [SELECT Id FROM BusinessHours WHERE Name = 'Webhelp' AND IsActive = true LIMIT 1].Id;
        for (Case c : newCases) {
            Case oldC = oldMap.get(c.Id);
            if (oldC == null) continue;
            Boolean statusChanged = oldC.Status != c.Status;
            // 1. Status date stamping
            if (statusChanged) {
                if (c.Status == STATUS_WORK_IN_PROGRESS) c.TECHWorkinProgressDate__c = System.now();
                if (c.Status == STATUS_PREVIEW) c.TECHPreviewDate__c = System.now();
                if (c.Status == STATUS_VALIDATED) c.ValidationDate__c = System.now();
            }
            // 2. On Hold start
            if (oldC.On_Hold__c == false && c.On_Hold__c == true && isOnHoldEligibleStatus(c.Status)) startOnHold(c);
            // 3. Status change while still On Hold: closes the segment of the previous status and restarts the tracking for the new one
            if (oldC.On_Hold__c == true && c.On_Hold__c == true && statusChanged && isOnHoldEligibleStatus(oldC.Status) && isOnHoldEligibleStatus(c.Status)) {
                closeOnHold(c, oldC, bhId);
                startOnHold(c);
            }
            // 4. On Hold end
            if (oldC.On_Hold__c == true && c.On_Hold__c == false) {
                closeOnHold(c, oldC, bhId);
                c.TECH_OnHoldStart__c = null;
                c.TECH_OnHoldStatus__c = null;
            }
            // 5. Phase durations (Work in progress → Validated is used when Preview is skipped)
            if (statusChanged) {
                setPhaseDuration(c, oldC, STATUS_NEW, STATUS_WORK_IN_PROGRESS, Case.TECHNewDate__c, Case.TECHWorkinProgressDate__c, Case.OnHoldNewDuration__c, Case.NewtoWorkinProgressDuration__c, bhId);
                setPhaseDuration(c, oldC, STATUS_WORK_IN_PROGRESS, STATUS_PREVIEW, Case.TECHWorkinProgressDate__c, Case.TECHPreviewDate__c, Case.OnHoldWIPDuration__c, Case.WorkinProgresstoPreviewDuration__c, bhId);
                setPhaseDuration(c, oldC, STATUS_PREVIEW, STATUS_VALIDATED, Case.TECHPreviewDate__c, Case.ValidationDate__c, Case.OnHoldPreviewDuration__c, Case.PreviewtoValidationDuration__c, bhId);
                setPhaseDuration(c, oldC, STATUS_WORK_IN_PROGRESS, STATUS_VALIDATED, Case.TECHWorkinProgressDate__c, Case.ValidationDate__c, Case.OnHoldWIPDuration__c, Case.WorkProgresstoValidationDuration__c, bhId);
            }
        }
    }

    // Statuses in which the On Hold time is tracked
    private static Boolean isOnHoldEligibleStatus(String status) {
        return status == STATUS_NEW || status == STATUS_WORK_IN_PROGRESS || status == STATUS_PREVIEW || status == STATUS_VALIDATED;
    }

    // Starts an On Hold segment for the Case's current status
    private static void startOnHold(Case c) {
        c.TECH_OnHoldStart__c = System.now();
        c.TECH_OnHoldStatus__c = c.Status;
    }

    // Closes the running On Hold segment and adds its business minutes to the durations of the status it was tracked for
    private static void closeOnHold(Case c, Case oldC, Id bhId) {
        Decimal holdMinutes = businessMinutesBetween(oldC.TECH_OnHoldStart__c, System.now(), bhId);
        addOnHoldDuration(c, oldC.TECH_OnHoldStatus__c, holdMinutes);
    }

    // Adds the On Hold minutes to the Case's total and to the duration of the status they were spent in
    private static void addOnHoldDuration(Case c, String status, Decimal holdMinutes) {
        if (holdMinutes == null || holdMinutes <= 0) return;
        addMinutes(c, Case.OnHoldDuration__c, holdMinutes);
        if (status == STATUS_NEW) addMinutes(c, Case.OnHoldNewDuration__c, holdMinutes);
        if (status == STATUS_WORK_IN_PROGRESS) addMinutes(c, Case.OnHoldWIPDuration__c, holdMinutes);
        if (status == STATUS_PREVIEW) addMinutes(c, Case.OnHoldPreviewDuration__c, holdMinutes);
        if (status == STATUS_VALIDATED) addMinutes(c, Case.OnHoldValidatedDuration__c, holdMinutes);
    }

    // Adds minutes to a duration field, an empty field counting as 0
    private static void addMinutes(Case c, Schema.SObjectField durationField, Decimal minutes) {
        Decimal currentMinutes = (Decimal) c.get(durationField);
        c.put(durationField, (currentMinutes == null ? 0 : currentMinutes) + minutes);
    }

    // On a fromStatus → toStatus change, sets the phase duration: business minutes between its start and end dates, minus the On Hold minutes of fromStatus (never below 0)
    private static void setPhaseDuration(Case c, Case oldC, String fromStatus, String toStatus, Schema.SObjectField startField, Schema.SObjectField endField, Schema.SObjectField onHoldField, Schema.SObjectField durationField, Id bhId) {
        if (oldC.Status != fromStatus || c.Status != toStatus) return;
        Decimal totalMinutes = businessMinutesBetween((Datetime) c.get(startField), (Datetime) c.get(endField), bhId);
        Decimal onHoldMinutes = (Decimal) c.get(onHoldField);
        c.put(durationField, Math.max(0, totalMinutes - (onHoldMinutes == null ? 0 : onHoldMinutes)));
    }

    // Business minutes between two dates, 0 when a date is missing or the range is empty
    private static Decimal businessMinutesBetween(Datetime startDt, Datetime endDt, Id bhId) {
        if (startDt == null || endDt == null || startDt >= endDt) return 0;
        Long diffMs = BusinessHours.diff(bhId, startDt, endDt);
        if (diffMs == null || diffMs <= 0) return 0;
        return (Decimal) diffMs / MS_TO_MINUTES;
    }
}