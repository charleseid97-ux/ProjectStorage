/**
 * Created by Noor on 3/15/2021.
 * @description Shared utilities: Custom Metadata settings readers (legal entity roles, agreement roles, global settings, URLs) and convertFieldValue,
 *              which turns a value written as text in a configuration (e.g. ApprovalActionConfig__mdt.FieldValue__c) into the type of the field it is written to.
 * @testClass Utils_Test
 * @coverage 89%   [01-12-26]
 * @lastModifiedBy Charles EID   [30-11-26]
 */

public with sharing class Utils {

    public class FieldValueException extends Exception {}

    public static Map<String, LegalEntityRoleMapping__mdt> legalEntityRoleMapping {get; set;}

    public static Map<String, Global_Settings__mdt> globalSettings {get; set;}

    public static Map<String, String> agreementRoleMapping {get; set;}

    /**
     * @author Noor
     * @date 3/15/2021.
     * @description Get All settings in the Custom meta data for legalEntityRoleMapping
     *
     * @return
     */
    public static Map<String, LegalEntityRoleMapping__mdt> getLegalEntityRoleMapping() {
        if(legalEntityRoleMapping == null || legalEntityRoleMapping.isEmpty()) {
            legalEntityRoleMapping = new Map<String, LegalEntityRoleMapping__mdt>();
            for (LegalEntityRoleMapping__mdt  mdt : [SELECT Id, DeveloperName, Label, Source__c, Result__c FROM LegalEntityRoleMapping__mdt]) legalEntityRoleMapping.put(mdt.Label, mdt);
        }

        return legalEntityRoleMapping;
    }

    @AuraEnabled(Cacheable = true)
    public static String getURLBoard() {
        Map<String, Global_Settings__mdt> values = Global_Settings__mdt.getAll();
        return values.get('board').Value__c;
    }

    @AuraEnabled(Cacheable = true)
    public static String getURLProjection() {
        Map<String, Global_Settings__mdt> values = Global_Settings__mdt.getAll();
        return values.get('projection').Value__c;
    }

    /**
     * @author Noor
     * @date 16/01/2021
     * @description get all Custom metadata to map code type and agreement role
     * @return Map<String, Agreement_Role_Mapping__mdt>
     */
    public static Map<String, String> getAgreementRoleSettings() {
        if(agreementRoleMapping == null || agreementRoleMapping.isEmpty()) {
            agreementRoleMapping = new Map<String, String>();
            for (Agreement_Role_Mapping__mdt mdt : Agreement_Role_Mapping__mdt.getAll().values()) agreementRoleMapping.put(mdt.Label, mdt.AgreementRole__c);
        }
        return agreementRoleMapping;
    }

    /**
     * @author Noor
     * @date 16/01/2021
     * @description get all Global_Settings__mdt entries
     * @return Map<String, Global_Settings__mdt>
     */
    public static Map<String, Global_Settings__mdt> getGlobalSettings() {
        if(globalSettings == null || globalSettings.isEmpty()) {
            globalSettings = new Map<String, Global_Settings__mdt>();
            for (Global_Settings__mdt mdt : Global_Settings__mdt.getAll().values()) globalSettings.put(mdt.DeveloperName, mdt);
        }

        return globalSettings;
    }

    /**
    * @author Noor
    * @date 08/11/2022
    * @description get all Global_Settings__mdt entries by label
    * @return Map<String, Global_Settings__mdt>
    */
    public static Map<String, Global_Settings__mdt> getGlobalSettingsByLabel() {
        if(globalSettings == null || globalSettings.isEmpty()) {
            globalSettings = new Map<String, Global_Settings__mdt>();
            for (Global_Settings__mdt mdt : Global_Settings__mdt.getAll().values()) globalSettings.put(mdt.Label, mdt);
        }

        return globalSettings;
    }

    // Value written as text converted to the type of objectType.fieldApiName (Schema.DisplayType): Checkbox true / false, Date YYYY-MM-DD, Date/Time ISO 8601, numbers with a dot, RecordTypeId the record type DeveloperName (or an Id), other lookups an Id, any other type as is; blank clears the field (false for a Checkbox)
    public static Object convertFieldValue(Schema.SObjectType objectType, String fieldApiName, String value) {
        Schema.SObjectField fieldToken = objectType.getDescribe().fields.getMap().get(fieldApiName);
        if (fieldToken == null) throw new FieldValueException('Field ' + fieldApiName + ' not found on ' + objectType + '.');
        Schema.DescribeFieldResult field = fieldToken.getDescribe();
        if (String.isBlank(value)) return field.getType() == Schema.DisplayType.BOOLEAN ? (Object) false : null;

        String text = value.trim();
        try {
            switch on field.getType() {
                when BOOLEAN {
                    if (!text.equalsIgnoreCase('true') && !text.equalsIgnoreCase('false')) throw new FieldValueException('expected true or false');
                    return Boolean.valueOf(text);
                }
                when DATE {
                    return Date.valueOf(text);
                }
                when DATETIME {
                    return (Datetime) JSON.deserialize('"' + text + '"', Datetime.class);
                }
                when INTEGER {
                    return Integer.valueOf(text);
                }
                when LONG {
                    return Long.valueOf(text);
                }
                when DOUBLE, CURRENCY, PERCENT {
                    return Decimal.valueOf(text);
                }
                when REFERENCE {
                    return fieldApiName.equalsIgnoreCase('RecordTypeId') ? getRecordTypeId(objectType, text) : Id.valueOf(text);
                }
                when ID {
                    return Id.valueOf(text);
                }
                when else {
                    return text;
                }
            }
        }
        catch (Exception e) {
            throw new FieldValueException('Value "' + text + '" can\'t be written to ' + objectType + '.' + fieldApiName + ' (' + field.getType() + '): ' + e.getMessage());
        }
    }

    // Record type of an object by DeveloperName (portable across orgs), or the Id itself when an Id is given
    private static Id getRecordTypeId(Schema.SObjectType objectType, String developerNameOrId) {
        Schema.RecordTypeInfo info = objectType.getDescribe().getRecordTypeInfosByDeveloperName().get(developerNameOrId);
        if (info != null) return info.getRecordTypeId();
        try {
            return Id.valueOf(developerNameOrId);
        }
        catch (StringException e) {
            throw new FieldValueException('no record type with this DeveloperName');
        }
    }
}