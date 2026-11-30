/**
 * @description       : Calculates Case phase and on-hold durations in business minutes
 * @author            : Mira EID
 * @group             :
 * @last modified on  : 26-11-2026
 * @last modified by  : Mira EID
**/
public class CaseWorkingHours {

    // BusinessHours.diff() returns milliseconds.
    // Divide by 60,000 to convert milliseconds into minutes.
    private static final Long MS_TO_MINUTES = 1000 * 60;

    public static void durationCalculation(
        List<Case> newCases,
        Map<Id, Case> oldMap
    ) {
        Id bhId = [
            SELECT Id
            FROM BusinessHours
            WHERE Name = 'Webhelp'
            AND IsActive = true
            LIMIT 1
        ].Id;

        for (Case c : newCases) {

            Case oldC = oldMap.get(c.Id);

            if (oldC == null) {
                continue;
            }

            /* ===================================================
             * 1. STATUS DATE STAMPING
             * =================================================== */

            if (oldC.Status != c.Status) {

                if (c.Status == 'Work in progress') {
                    c.TECHWorkinProgressDate__c = System.now();
                }

                if (c.Status == 'Preview') {
                    c.TECHPreviewDate__c = System.now();
                }

                if (c.Status == 'Validated') {
                    c.ValidationDate__c = System.now();
                }
            }

            /* ===================================================
             * 2. ON HOLD START
             * =================================================== */

            if (
                oldC.On_Hold__c == false &&
                c.On_Hold__c == true &&
                isOnHoldEligibleStatus(c.Status)
            ) {
                c.TECH_OnHoldStart__c = System.now();
                c.TECH_OnHoldStatus__c = c.Status;
            }

            /* ===================================================
             * 3. STATUS CHANGE WHILE STILL ON HOLD
             * =================================================== */

            if (
                oldC.On_Hold__c == true &&
                c.On_Hold__c == true &&
                oldC.Status != c.Status &&
                isOnHoldEligibleStatus(oldC.Status) &&
                isOnHoldEligibleStatus(c.Status)
            ) {
                Decimal holdMinutes = businessMinutesBetween(
                    oldC.TECH_OnHoldStart__c,
                    System.now(),
                    bhId
                );

                addOnHoldDuration(
                    c,
                    oldC.TECH_OnHoldStatus__c,
                    holdMinutes
                );

                // Restart On Hold tracking for the new status
                c.TECH_OnHoldStart__c = System.now();
                c.TECH_OnHoldStatus__c = c.Status;
            }

            /* ===================================================
             * 4. ON HOLD END
             * =================================================== */

            if (
                oldC.On_Hold__c == true &&
                c.On_Hold__c == false
            ) {
                Decimal holdMinutes = businessMinutesBetween(
                    oldC.TECH_OnHoldStart__c,
                    System.now(),
                    bhId
                );

                addOnHoldDuration(
                    c,
                    oldC.TECH_OnHoldStatus__c,
                    holdMinutes
                );

                c.TECH_OnHoldStart__c = null;
                c.TECH_OnHoldStatus__c = null;
            }

            /* ===================================================
             * 5. PHASE DURATION CALCULATIONS
             * =================================================== */

            /*
             * New → Work in Progress
             *
             * Duration =
             * Business minutes between New and WIP
             * MINUS On Hold minutes accumulated during New.
             */
            if (
                oldC.Status != c.Status &&
                oldC.Status == 'New' &&
                c.Status == 'Work in progress'
            ) {
                Decimal totalMinutes = businessMinutesBetween(
                    c.TECHNewDate__c,
                    c.TECHWorkinProgressDate__c,
                    bhId
                );

                Decimal onHoldNewMinutes =
                    c.OnHoldNewDuration__c == null
                    ? 0
                    : c.OnHoldNewDuration__c;

                c.NewtoWorkinProgressDuration__c =
                    Math.max(
                        0,
                        totalMinutes - onHoldNewMinutes
                    );
            }

            /*
             * Work in Progress → Preview
             *
             * Duration =
             * Business minutes between WIP and Preview
             * MINUS On Hold minutes accumulated during WIP.
             */
            if (
                oldC.Status != c.Status &&
                oldC.Status == 'Work in progress' &&
                c.Status == 'Preview'
            ) {
                Decimal totalMinutes = businessMinutesBetween(
                    c.TECHWorkinProgressDate__c,
                    c.TECHPreviewDate__c,
                    bhId
                );

                Decimal onHoldWIPMinutes =
                    c.OnHoldWIPDuration__c == null
                    ? 0
                    : c.OnHoldWIPDuration__c;

                c.WorkinProgresstoPreviewDuration__c =
                    Math.max(
                        0,
                        totalMinutes - onHoldWIPMinutes
                    );
            }

            /*
             * Preview → Validated
             *
             * Duration =
             * Business minutes between Preview and Validation
             * MINUS On Hold minutes accumulated during Preview.
             */
            if (
                oldC.Status != c.Status &&
                oldC.Status == 'Preview' &&
                c.Status == 'Validated'
            ) {
                Decimal totalMinutes = businessMinutesBetween(
                    c.TECHPreviewDate__c,
                    c.ValidationDate__c,
                    bhId
                );

                Decimal onHoldPreviewMinutes =
                    c.OnHoldPreviewDuration__c == null
                    ? 0
                    : c.OnHoldPreviewDuration__c;

                c.PreviewtoValidationDuration__c =
                    Math.max(
                        0,
                        totalMinutes - onHoldPreviewMinutes
                    );
            }

            /*
             * Work in Progress → Validated
             *
             * Used when Preview is skipped.
             */
            if (
                oldC.Status != c.Status &&
                oldC.Status == 'Work in progress' &&
                c.Status == 'Validated'
            ) {
                Decimal totalMinutes = businessMinutesBetween(
                    c.TECHWorkinProgressDate__c,
                    c.ValidationDate__c,
                    bhId
                );

                Decimal onHoldWIPMinutes =
                    c.OnHoldWIPDuration__c == null
                    ? 0
                    : c.OnHoldWIPDuration__c;

                c.WorkProgresstoValidationDuration__c =
                    Math.max(
                        0,
                        totalMinutes - onHoldWIPMinutes
                    );
            }
        }
    }

    /* ===========================================================
     * ON HOLD ELIGIBLE STATUSES
     * =========================================================== */

    private static Boolean isOnHoldEligibleStatus(String status) {

        return status == 'New'
            || status == 'Work in progress'
            || status == 'Preview'
            || status == 'Validated';
    }

    /* ===========================================================
     * ADD ON HOLD DURATION
     * =========================================================== */

    private static void addOnHoldDuration(
        Case c,
        String status,
        Decimal holdMinutes
    ) {

        if (holdMinutes == null || holdMinutes <= 0) {
            return;
        }

        /*
         * Total On Hold duration for the Case
         */
        c.OnHoldDuration__c =
            (c.OnHoldDuration__c == null
                ? 0
                : c.OnHoldDuration__c)
            + holdMinutes;

        /*
         * On Hold during New
         */
        if (status == 'New') {

            c.OnHoldNewDuration__c =
                (c.OnHoldNewDuration__c == null
                    ? 0
                    : c.OnHoldNewDuration__c)
                + holdMinutes;
        }

        /*
         * On Hold during Work in Progress
         */
        if (status == 'Work in progress') {

            c.OnHoldWIPDuration__c =
                (c.OnHoldWIPDuration__c == null
                    ? 0
                    : c.OnHoldWIPDuration__c)
                + holdMinutes;
        }

        /*
         * On Hold during Preview
         */
        if (status == 'Preview') {

            c.OnHoldPreviewDuration__c =
                (c.OnHoldPreviewDuration__c == null
                    ? 0
                    : c.OnHoldPreviewDuration__c)
                + holdMinutes;
        }

        /*
         * On Hold during Validated
         */
        if (status == 'Validated') {

            c.OnHoldValidatedDuration__c =
                (c.OnHoldValidatedDuration__c == null
                    ? 0
                    : c.OnHoldValidatedDuration__c)
                + holdMinutes;
        }
    }

    /* ===========================================================
     * BUSINESS MINUTES CALCULATION
     * =========================================================== */

    private static Decimal businessMinutesBetween(
        Datetime startDt,
        Datetime endDt,
        Id bhId
    ) {

        if (
            startDt == null ||
            endDt == null ||
            startDt >= endDt
        ) {
            return 0;
        }

        Long diffMs = BusinessHours.diff(
            bhId,
            startDt,
            endDt
        );

        if (diffMs == null || diffMs <= 0) {
            return 0;
        }

        return (Decimal) diffMs / MS_TO_MINUTES;
    }
}