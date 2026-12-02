/**
 * Created by noorgoolamnabee on 08/10/2021.
 * @description Tests of Utils: settings readers and convertFieldValue (one value per field type, blank values, invalid values).
 * @covers Utils   89%   [01-12-26]
 * @lastModifiedBy Charles EID   [30-11-26]
 */

@IsTest
private class Utils_Test {
    @IsTest
    static void testBehavior() {
        Utils.getURLBoard();

        Utils.getURLProjection();

        Utils.getLegalEntityRoleMapping();
    }

    @IsTest
    static void testConvertFieldValue() {
        Id anyRecordTypeId = Convention__c.SObjectType.getDescribe().getRecordTypeInfosByDeveloperName().values()[0].getRecordTypeId();
        String anyRecordTypeName = Convention__c.SObjectType.getDescribe().getRecordTypeInfosByDeveloperName().values()[0].getDeveloperName();
        Id userId = UserInfo.getUserId();

        Test.startTest();

        Object checked = Utils.convertFieldValue(Opportunity.SObjectType, 'IsPrivate', 'TRUE');
        Object blankCheckbox = Utils.convertFieldValue(Opportunity.SObjectType, 'IsPrivate', ' ');
        Object closeDate = Utils.convertFieldValue(Opportunity.SObjectType, 'CloseDate', '2026-11-30');
        Object amount = Utils.convertFieldValue(Opportunity.SObjectType, 'Amount', '1234.5');
        Object employees = Utils.convertFieldValue(Account.SObjectType, 'NumberOfEmployees', '12');
        Object activityDateTime = Utils.convertFieldValue(Event.SObjectType, 'ActivityDateTime', '2026-11-30T10:15:00Z');
        Object recordTypeByName = Utils.convertFieldValue(Convention__c.SObjectType, 'RecordTypeId', anyRecordTypeName);
        Object recordTypeById = Utils.convertFieldValue(Convention__c.SObjectType, 'RecordTypeId', anyRecordTypeId);
        Object owner = Utils.convertFieldValue(Account.SObjectType, 'OwnerId', userId);
        Object name = Utils.convertFieldValue(Account.SObjectType, 'Name', ' Carmignac ');
        Object blankText = Utils.convertFieldValue(Account.SObjectType, 'Name', null);
        List<String> errors = new List<String>();
        for (List<String> invalid : new List<List<String>>{ new List<String>{ 'IsPrivate', 'yes' }, new List<String>{ 'CloseDate', '30/11/2026' }, new List<String>{ 'Amount', '12,5' }, new List<String>{ 'UnknownField__c', 'x' } }) {
            try {
                Utils.convertFieldValue(Opportunity.SObjectType, invalid[0], invalid[1]);
            }
            catch (Utils.FieldValueException e) {
                errors.add(e.getMessage());
            }
        }
        try {
            Utils.convertFieldValue(Convention__c.SObjectType, 'RecordTypeId', 'No_Such_Record_Type');
        }
        catch (Utils.FieldValueException e) {
            errors.add(e.getMessage());
        }

        Test.stopTest();

        Assert.areEqual(true, checked, 'TRUE is converted to a checked Checkbox');
        Assert.areEqual(false, blankCheckbox, 'A blank value unchecks a Checkbox');
        Assert.areEqual(Date.newInstance(2026, 11, 30), closeDate, 'A Date is read as YYYY-MM-DD');
        Assert.areEqual(1234.5, amount, 'A Currency is read with a dot');
        Assert.areEqual(12, employees, 'An Integer is read as a number');
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 30, 10, 15, 0), activityDateTime, 'A Date/Time is read as ISO 8601');
        Assert.areEqual(anyRecordTypeId, recordTypeByName, 'RecordTypeId is read from the record type DeveloperName');
        Assert.areEqual(anyRecordTypeId, recordTypeById, 'RecordTypeId also accepts an Id');
        Assert.areEqual(userId, owner, 'A lookup is read as an Id');
        Assert.areEqual('Carmignac', name, 'A text value is trimmed and kept as is');
        Assert.isNull(blankText, 'A blank value clears a text field');
        Assert.areEqual(5, errors.size(), 'Each invalid value or unknown field throws a FieldValueException: ' + errors);
    }
}