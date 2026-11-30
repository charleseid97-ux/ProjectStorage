/**
 * @description       : Test class for CaseWorkingHours
 * @author            : Mira EID
 * @group             :
 * @last modified on  : 26-11-2026
 * @last modified by  : Mira EID
**/
@IsTest
private class CaseWorkingHoursTest {

    /*
     * Creates a Case in New status.
     */
    private static Case createNewCase() {

        Case c = TestDataFactory.getCase();
        c.Status = 'New';

        insert c;

        /*
         * Set a date sufficiently far in the past so that the
         * BusinessHours.diff calculation contains business minutes.
         */
        c.TECHNewDate__c = System.now().addDays(-7);
        update c;

        return c;
    }

    /*
     * Returns the Case with all fields used by CaseWorkingHours.
     */
    private static Case getCaseWithDurations(Id caseId) {

        return [
            SELECT
                Id,
                Status,
                On_Hold__c,
                TECHNewDate__c,
                TECHWorkinProgressDate__c,
                TECHPreviewDate__c,
                ValidationDate__c,
                TECH_OnHoldStart__c,
                TECH_OnHoldStatus__c,
                OnHoldDuration__c,
                OnHoldNewDuration__c,
                OnHoldWIPDuration__c,
                OnHoldPreviewDuration__c,
                OnHoldValidatedDuration__c,
                NewtoWorkinProgressDuration__c,
                WorkinProgresstoPreviewDuration__c,
                PreviewtoValidationDuration__c,
                WorkProgresstoValidationDuration__c
            FROM Case
            WHERE Id = :caseId
        ];
    }

    /*
     * Covers:
     * New → Work in progress
     * Work in progress → Preview
     * Preview → Validated
     */
    @IsTest
    static void testCompleteStatusPath() {

        Case c = createNewCase();

        Test.startTest();

        // New → Work in progress
        c.Status = 'Work in progress';
        update c;

        c = getCaseWithDurations(c.Id);

        System.assertNotEquals(
            null,
            c.TECHWorkinProgressDate__c,
            'The Work in Progress date should be populated.'
        );

        System.assertNotEquals(
            null,
            c.NewtoWorkinProgressDuration__c,
            'The New to Work in Progress duration should be calculated.'
        );

        System.assert(
            c.NewtoWorkinProgressDuration__c > 0,
            'The New to Work in Progress duration should be greater than zero.'
        );

        c.TECHWorkinProgressDate__c = System.now().addDays(-7);
        update c;

        // Work in progress → Preview
        c.Status = 'Preview';
        update c;

        c = getCaseWithDurations(c.Id);

        System.assertNotEquals(
            null,
            c.TECHPreviewDate__c,
            'The Preview date should be populated.'
        );

        System.assertNotEquals(
            null,
            c.WorkinProgresstoPreviewDuration__c,
            'The Work in Progress to Preview duration should be calculated.'
        );

        System.assert(
            c.WorkinProgresstoPreviewDuration__c > 0,
            'The Work in Progress to Preview duration should be greater than zero.'
        );

        c.TECHPreviewDate__c = System.now().addDays(-7);
        update c;

        // Preview → Validated
        c.Status = 'Validated';
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assertEquals('Validated', result.Status);

        System.assertNotEquals(
            null,
            result.ValidationDate__c,
            'The validation date should be populated.'
        );

        System.assertNotEquals(
            null,
            result.PreviewtoValidationDuration__c,
            'The Preview to Validation duration should be calculated.'
        );

        System.assert(
            result.PreviewtoValidationDuration__c > 0,
            'The Preview to Validation duration should be greater than zero.'
        );
    }

    /*
     * Covers:
     * Work in progress → Validated
     */
    @IsTest
    static void testWorkInProgressDirectlyToValidated() {

        Case c = createNewCase();

        Test.startTest();

        c.Status = 'Work in progress';
        update c;

        c = getCaseWithDurations(c.Id);

        c.TECHWorkinProgressDate__c = System.now().addDays(-7);
        update c;

        c.Status = 'Validated';
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assertEquals('Validated', result.Status);

        System.assertNotEquals(
            null,
            result.WorkProgresstoValidationDuration__c,
            'The Work in Progress to Validation duration should be calculated.'
        );

        System.assert(
            result.WorkProgresstoValidationDuration__c > 0,
            'The Work in Progress to Validation duration should be greater than zero.'
        );
    }

    /*
     * NEW TEST
     *
     * Covers:
     * Starting On Hold in New
     * Ending On Hold in New
     * OnHoldNewDuration__c
     * Total On Hold duration
     */
    @IsTest
    static void testStartAndEndOnHoldInNew() {

        Case c = createNewCase();

        Test.startTest();

        // Start On Hold while Case is New
        c = getCaseWithDurations(c.Id);
        c.On_Hold__c = true;
        update c;

        c = getCaseWithDurations(c.Id);

        System.assertNotEquals(
            null,
            c.TECH_OnHoldStart__c,
            'The On Hold start date should be populated in New.'
        );

        System.assertEquals(
            'New',
            c.TECH_OnHoldStatus__c,
            'The tracked On Hold status should be New.'
        );

        // Simulate several days On Hold
        c.TECH_OnHoldStart__c = System.now().addDays(-7);
        update c;

        // End On Hold while still New
        c.On_Hold__c = false;
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assertEquals(
            false,
            result.On_Hold__c
        );

        System.assertEquals(
            null,
            result.TECH_OnHoldStart__c,
            'The On Hold start should be cleared.'
        );

        System.assertEquals(
            null,
            result.TECH_OnHoldStatus__c,
            'The tracked On Hold status should be cleared.'
        );

        System.assertNotEquals(
            null,
            result.OnHoldNewDuration__c,
            'New On Hold duration should be calculated.'
        );

        System.assert(
            result.OnHoldNewDuration__c > 0,
            'New On Hold duration should be greater than zero.'
        );

        System.assertNotEquals(
            null,
            result.OnHoldDuration__c,
            'Total On Hold duration should be calculated.'
        );

        System.assertEquals(
            result.OnHoldDuration__c,
            result.OnHoldNewDuration__c,
            'Total On Hold should equal New On Hold duration.'
        );
    }

    /*
     * NEW TEST
     *
     * Covers:
     * New On Hold duration being excluded from
     * New → Work in progress duration.
     */
    @IsTest
    static void testNewToWorkInProgressExcludesOnHold() {

        Case c = createNewCase();

        // Start On Hold in New
        c.On_Hold__c = true;
        update c;

        c = getCaseWithDurations(c.Id);

        /*
         * Simulate that the Case has been On Hold
         * for part of its time in New.
         */
        c.TECH_OnHoldStart__c = System.now().addDays(-3);
        update c;

        Test.startTest();

        // End On Hold
        c.On_Hold__c = false;
        update c;

        c = getCaseWithDurations(c.Id);

        Decimal newHoldDuration = c.OnHoldNewDuration__c;

        System.assert(
            newHoldDuration > 0,
            'New On Hold duration should exist before moving to WIP.'
        );

        // New → Work in progress
        c.Status = 'Work in progress';
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assertNotEquals(
            null,
            result.NewtoWorkinProgressDuration__c,
            'New to WIP duration should be calculated.'
        );

        System.assert(
            result.NewtoWorkinProgressDuration__c >= 0,
            'New to WIP duration cannot be negative.'
        );

        System.assert(
            result.OnHoldNewDuration__c > 0,
            'New On Hold duration should be preserved.'
        );
    }

    /*
     * NEW TEST
     *
     * Covers:
     * New → Work in progress while remaining On Hold.
     *
     * The New On Hold segment must be closed and
     * a new WIP On Hold segment must start.
     */
    @IsTest
    static void testNewToWIPWhileStillOnHold() {

        Case c = createNewCase();

        // Start On Hold in New
        c.On_Hold__c = true;
        update c;

        c = getCaseWithDurations(c.Id);

        // Simulate time On Hold in New
        c.TECH_OnHoldStart__c = System.now().addDays(-7);
        update c;

        Test.startTest();

        // Change status but remain On Hold
        c.Status = 'Work in progress';
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assertEquals(
            true,
            result.On_Hold__c,
            'Case should remain On Hold.'
        );

        System.assertEquals(
            'Work in progress',
            result.TECH_OnHoldStatus__c,
            'On Hold tracking should switch from New to WIP.'
        );

        System.assertNotEquals(
            null,
            result.TECH_OnHoldStart__c,
            'A new On Hold start should exist for WIP.'
        );

        System.assertNotEquals(
            null,
            result.OnHoldNewDuration__c,
            'New On Hold duration should have been accumulated.'
        );

        System.assert(
            result.OnHoldNewDuration__c > 0,
            'New On Hold duration should be greater than zero.'
        );

        System.assertNotEquals(
            null,
            result.NewtoWorkinProgressDuration__c,
            'New to WIP duration should still be calculated.'
        );
    }

    /*
     * Covers:
     * Starting On Hold
     * Ending On Hold
     * Work in progress accumulation
     */
    @IsTest
    static void testStartAndEndOnHoldInWorkInProgress() {

        Case c = createNewCase();

        c.Status = 'Work in progress';
        update c;

        Test.startTest();

        c = getCaseWithDurations(c.Id);
        c.On_Hold__c = true;
        update c;

        c = getCaseWithDurations(c.Id);

        System.assertNotEquals(null, c.TECH_OnHoldStart__c);

        System.assertEquals(
            'Work in progress',
            c.TECH_OnHoldStatus__c
        );

        c.TECH_OnHoldStart__c = System.now().addDays(-7);
        update c;

        c.On_Hold__c = false;
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assert(result.OnHoldDuration__c > 0);
        System.assert(result.OnHoldWIPDuration__c > 0);

        System.assertEquals(
            result.OnHoldDuration__c,
            result.OnHoldWIPDuration__c
        );
    }

    /*
     * Covers:
     * WIP → Preview while remaining On Hold
     */
    @IsTest
    static void testStatusChangeWhileStillOnHold() {

        Case c = createNewCase();

        c.Status = 'Work in progress';
        update c;

        c = getCaseWithDurations(c.Id);
        c.On_Hold__c = true;
        update c;

        c = getCaseWithDurations(c.Id);
        c.TECH_OnHoldStart__c = System.now().addDays(-7);
        update c;

        Test.startTest();

        c.Status = 'Preview';
        update c;

        c = getCaseWithDurations(c.Id);

        System.assertEquals(true, c.On_Hold__c);
        System.assertEquals('Preview', c.TECH_OnHoldStatus__c);
        System.assert(c.OnHoldWIPDuration__c > 0);

        c.TECH_OnHoldStart__c = System.now().addDays(-7);
        update c;

        c.On_Hold__c = false;
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assert(
            result.OnHoldPreviewDuration__c > 0
        );

        System.assert(
            result.OnHoldDuration__c >=
            result.OnHoldWIPDuration__c +
            result.OnHoldPreviewDuration__c
        );
    }

    /*
     * Covers:
     * On Hold while Validated
     */
    @IsTest
    static void testOnHoldInValidatedStatus() {

        Case c = createNewCase();

        c.Status = 'Work in progress';
        update c;

        c = getCaseWithDurations(c.Id);
        c.TECHWorkinProgressDate__c = System.now().addDays(-7);
        update c;

        c.Status = 'Validated';
        update c;

        Test.startTest();

        c = getCaseWithDurations(c.Id);
        c.On_Hold__c = true;
        update c;

        c = getCaseWithDurations(c.Id);

        System.assertEquals(
            'Validated',
            c.TECH_OnHoldStatus__c
        );

        c.TECH_OnHoldStart__c = System.now().addDays(-7);
        update c;

        c.On_Hold__c = false;
        update c;

        Test.stopTest();

        Case result = getCaseWithDurations(c.Id);

        System.assertNotEquals(
            null,
            result.OnHoldValidatedDuration__c
        );

        System.assert(
            result.OnHoldValidatedDuration__c > 0
        );
    }
}