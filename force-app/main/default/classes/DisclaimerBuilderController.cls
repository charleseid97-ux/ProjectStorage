/** ──────────────────────────────────────
 * @description Lightning Web Component controller for the Disclaimer Builder screen.
 *              Each Narrative Type is searched as its DisclaimerTypeSetting__mdt says (a Type without an active setting is never searched):
 *                Selection: the narratives matching the selected Countries / Language / Media with the Sub Types selected in the Type's step 2 box (Type => Sub Types map);
 *                Logical Rule: the narratives matching the same filters whose rule passes for the selected products (DisclaimerLogicalRules, only called when some are found);
 *                Default: the narratives of the selected countries or without country, in the selected language, whatever the media, products and Sub Types.
 *              Concatenates their Content__c per Footnote / End Disclaimer bucket, and persists the resulting Disclaimer__c (country labels) + DisclaimerDetail__c records.
 *              Builder options: Country / Language / Media from the field describe (step 1), and per record type the step 2 boxes of the Selection Types, in their setting order, with their label and filter type,
 *                built from the narratives matching the step 1 settings (same filter as the search, so every Sub Type offered finds narratives), the Sub Types active and valid for their Type (dependency).
 * @author Charles EID
 * @testClass DisclaimerBuilderControllerTest
 * @coverage 100%   [04-12-26]
 * @lastModifiedBy Charles EID   [04-12-26]
 ────────────────────────────────────── */
public with sharing class DisclaimerBuilderController {

    @TestVisible
    private static final String FOOTNOTE_RECORD_TYPE = 'FootnoteDisclaimer';
    @TestVisible
    private static final String END_DISCLAIMER_RECORD_TYPE = 'EndDisclaimer';
    @TestVisible
    private static final String SELECTION_BEHAVIOR = 'Selection';
    @TestVisible
    private static final String LOGICAL_RULE_BEHAVIOR = 'Logical Rule';
    @TestVisible
    private static final String DEFAULT_BEHAVIOR = 'Default';
    @TestVisible
    private static final String DUAL_COLUMN_FILTER = 'Dual-column';
    // Type__c and SubType__c values in picklist order: a Type's position is its bit in the Sub Types' dependency bitmap (validFor)
    private static final List<Schema.PicklistEntry> TYPE_ENTRIES = Narrative__c.Type__c.getDescribe().getPicklistValues();
    private static final List<Schema.PicklistEntry> SUB_TYPE_ENTRIES = Narrative__c.SubType__c.getDescribe().getPicklistValues();
    // Active Type__c entries by lower-case value: a setting's Type is matched to its picklist value whatever its case
    private static final Map<String, Schema.PicklistEntry> TYPE_ENTRY_BY_VALUE = getActiveEntryByValue(TYPE_ENTRIES);
    private static final String HEX_DIGITS = '0123456789abcdef';

    // Type settings given by the tests (custom metadata records cannot be inserted); otherwise the active records in their order, queried once
    @TestVisible
    private static List<DisclaimerTypeSetting__mdt> typeSettings;

    // Step 1 options (active Country, Language and Media values from the field describe), the record types of the tabs, and the valid products.
    @AuraEnabled(cacheable=true)
    public static BuilderOptions getBuilderOptions() {
        Map<String, Schema.RecordTypeInfo> recordTypeByName = Schema.SObjectType.Narrative__c.getRecordTypeInfosByDeveloperName();
        BuilderOptions options = new BuilderOptions();
        options.footnoteRecordTypeId = recordTypeByName.get(FOOTNOTE_RECORD_TYPE).getRecordTypeId();
        options.endDisclaimerRecordTypeId = recordTypeByName.get(END_DISCLAIMER_RECORD_TYPE).getRecordTypeId();
        options.countries = getPicklistOptions(Narrative__c.Country__c);
        options.languages = getPicklistOptions(Narrative__c.Language__c);
        options.media = getPicklistOptions(Narrative__c.Media__c);
        for (Product__c product : [SELECT InternalShortName__c, ProductName__c FROM Product__c WHERE InternalShortName__c != null AND Validity__c = true ORDER BY InternalShortName__c]) {
            String label = String.isBlank(product.ProductName__c) ? product.InternalShortName__c : product.InternalShortName__c + ' - ' + product.ProductName__c;
            options.products.add(new Option(label, product.InternalShortName__c));
        }
        return options;
    }

    // Step 2 Type sections of each record type: only the Selection Types, with the Sub Types used by the narratives matching the step 1 settings.
    @AuraEnabled
    public static ContentOptions getContentOptions(String criteriaJson) {
        DisclaimerCriteria criteria = (DisclaimerCriteria) JSON.deserialize(criteriaJson, DisclaimerCriteria.class);
        Map<String, Object> binds = new Map<String, Object>{ 'selectionTypes' => getTypes(SELECTION_BEHAVIOR) };
        String narrativeQuery = 'SELECT RecordType.DeveloperName, Type__c, SubType__c FROM Narrative__c WHERE ' + getRecordTypeCondition(criteria, binds) + ' AND ' + getSettingsCondition(criteria, binds) + ' AND Type__c IN :selectionTypes AND SubType__c != null';
        List<Narrative__c> narratives = Database.queryWithBinds(narrativeQuery, binds, AccessLevel.USER_MODE);

        // Type => Sub Types used by the narratives of each record type
        Map<String, Map<String, Set<String>>> usedSubTypesByRecordType = new Map<String, Map<String, Set<String>>>{
            FOOTNOTE_RECORD_TYPE       => new Map<String, Set<String>>(),
            END_DISCLAIMER_RECORD_TYPE => new Map<String, Set<String>>()
        };
        Set<String> usedSubTypes = new Set<String>();
        for (Narrative__c narrative : narratives) {
            if (String.isBlank(narrative.Type__c)) continue;
            Map<String, Set<String>> usedSubTypesByType = usedSubTypesByRecordType.get(narrative.RecordType.DeveloperName);
            if (!usedSubTypesByType.containsKey(narrative.Type__c)) usedSubTypesByType.put(narrative.Type__c, new Set<String>());
            usedSubTypesByType.get(narrative.Type__c).add(narrative.SubType__c);
            usedSubTypes.add(narrative.SubType__c);
        }

        Map<String, Set<String>> validTypesBySubType = getValidTypesBySubType(usedSubTypes);
        ContentOptions options = new ContentOptions();
        options.footnote = buildTypeSections(usedSubTypesByRecordType.get(FOOTNOTE_RECORD_TYPE), validTypesBySubType);
        options.endDisclaimer = buildTypeSections(usedSubTypesByRecordType.get(END_DISCLAIMER_RECORD_TYPE), validTypesBySubType);
        return options;
    }

    @AuraEnabled
    public static NarrativeSearchResult searchNarratives(String criteriaJson) {
        DisclaimerCriteria criteria = (DisclaimerCriteria) JSON.deserialize(criteriaJson, DisclaimerCriteria.class);
        Set<String> selectionTypes = getTypes(SELECTION_BEHAVIOR);
        Set<String> logicalRuleTypes = getTypes(LOGICAL_RULE_BEHAVIOR);
        Set<String> defaultTypes = getTypes(DEFAULT_BEHAVIOR);

        // One branch per Selection Type with selected Sub Types (other keys sent by the client are ignored), plus every narrative of a Logical Rule Type (its rule decides afterwards)
        Map<String, Object> binds = new Map<String, Object>{ 'logicalRuleTypes' => logicalRuleTypes };
        List<String> typeConditions = new List<String>();
        for (String typeName : criteria.subTypesByType.keySet()) {
            List<String> subTypes = criteria.subTypesByType.get(typeName);
            if (!selectionTypes.contains(typeName) || subTypes == null || subTypes.isEmpty()) continue;
            Integer index = typeConditions.size();
            typeConditions.add('(Type__c = :type' + index + ' AND SubType__c IN :subTypes' + index + ')');
            binds.put('type' + index, typeName);
            binds.put('subTypes' + index, subTypes);
        }
        if (!logicalRuleTypes.isEmpty()) typeConditions.add('Type__c IN :logicalRuleTypes');

        // Narratives of the step 1 settings for these Types, plus the Default narratives
        List<String> searchConditions = new List<String>();
        if (!typeConditions.isEmpty()) searchConditions.add('(' + getSettingsCondition(criteria, binds) + ' AND (' + String.join(typeConditions, ' OR ') + '))');
        if (!defaultTypes.isEmpty()) searchConditions.add('(' + getDefaultCondition(criteria, defaultTypes, binds) + ')');
        NarrativeSearchResult result = new NarrativeSearchResult();
        if (searchConditions.isEmpty()) return result;

        String narrativeQuery = 'SELECT Id, Content__c, RecordType.DeveloperName, Type__c, SubType__c, Product__c'
                              + ' FROM Narrative__c'
                              + ' WHERE ' + getRecordTypeCondition(criteria, binds)
                              + ' AND (' + String.join(searchConditions, ' OR ') + ')'
                              + ' ORDER BY DisplayOrder__c NULLS LAST, Name';
        List<Narrative__c> foundNarratives = Database.queryWithBinds(narrativeQuery, binds, AccessLevel.USER_MODE);

        List<Narrative__c> narratives;
        try {
            narratives = DisclaimerLogicalRules.filter(foundNarratives, criteria.products, logicalRuleTypes);
        }
        catch (DisclaimerLogicalRules.LogicalRuleException e) {
            AuraHandledException auraException = new AuraHandledException(e.getMessage());
            auraException.setMessage(e.getMessage());
            throw auraException;
        }
        List<Narrative__c> footnotes = new List<Narrative__c>();
        List<Narrative__c> endDisclaimers = new List<Narrative__c>();
        for (Narrative__c narrative : narratives) {
            if (narrative.RecordType.DeveloperName == FOOTNOTE_RECORD_TYPE) {
                footnotes.add(narrative);
            }
            else {
                endDisclaimers.add(narrative);
            }
        }
        result.footnote = buildBucket(footnotes);
        result.endDisclaimer = buildBucket(endDisclaimers);
        return result;
    }

    @AuraEnabled
    public static Id buildDisclaimer(String criteriaJson, String previewJson) {
        DisclaimerCriteria criteria    = (DisclaimerCriteria) JSON.deserialize(criteriaJson, DisclaimerCriteria.class);
        NarrativeSearchResult preview  = (NarrativeSearchResult) JSON.deserialize(previewJson, NarrativeSearchResult.class);

        Disclaimer__c disclaimer = new Disclaimer__c(
            SelectedProducts__c         = String.join(criteria.products, ', '),
            SelectedTypesAndSubtypes__c = JSON.serializePretty(criteria.subTypesByType),
            SelectedMedia__c            = String.join(criteria.media, ', '),
            SelectedCountry__c          = getCountryLabels(criteria.countries),
            SelectedLanguage__c         = criteria.language
        );
        insert disclaimer;

        List<DisclaimerDetail__c> details = new List<DisclaimerDetail__c>{
            new DisclaimerDetail__c(
                Disclaimer__c       = disclaimer.Id,
                Type__c             = 'End Disclaimer',
                Content__c          = preview.endDisclaimer.content,
                SourceNarratives__c = String.join(preview.endDisclaimer.narrativeIds, ', ')
            ),
            new DisclaimerDetail__c(
                Disclaimer__c       = disclaimer.Id,
                Type__c             = 'Footnote',
                Content__c          = preview.footnote.content,
                SourceNarratives__c = String.join(preview.footnote.narrativeIds, ', ')
            )
        };
        insert details;

        return disclaimer.Id;
    }

    // Type settings: the ones given by the tests, otherwise the active records ordered by Sort Order then label
    private static List<DisclaimerTypeSetting__mdt> getTypeSettings() {
        if (typeSettings == null) typeSettings = [SELECT Type__c, SearchBehavior__c, FilterType__c, Label__c FROM DisclaimerTypeSetting__mdt WHERE IsActive__c = true ORDER BY SortOrder__c NULLS LAST, MasterLabel];
        return typeSettings;
    }

    // Active Type__c entry of a setting's Type, null when the Type is not an active picklist value (the setting is then ignored)
    private static Schema.PicklistEntry getTypeEntry(DisclaimerTypeSetting__mdt setting) {
        return String.isBlank(setting.Type__c) ? null : TYPE_ENTRY_BY_VALUE.get(setting.Type__c.toLowerCase());
    }

    // Type__c picklist values of the settings with the given search behavior
    private static Set<String> getTypes(String behavior) {
        Set<String> types = new Set<String>();
        for (DisclaimerTypeSetting__mdt setting : getTypeSettings()) {
            Schema.PicklistEntry typeEntry = getTypeEntry(setting);
            if (setting.SearchBehavior__c == behavior && typeEntry != null) types.add(typeEntry.getValue());
        }
        return types;
    }

    // Narratives of the disclaimer record types, or of the criteria's one (the tab searched).
    private static String getRecordTypeCondition(DisclaimerCriteria criteria, Map<String, Object> binds) {
        List<String> recordTypes = new List<String>{ FOOTNOTE_RECORD_TYPE, END_DISCLAIMER_RECORD_TYPE };
        if (criteria.recordTypeId != null) recordTypes = new List<String>{ Schema.SObjectType.Narrative__c.getRecordTypeInfosById().get(criteria.recordTypeId).getDeveloperName() };
        binds.put('recordTypes', recordTypes);
        return 'RecordType.DeveloperName IN :recordTypes';
    }

    // Narratives of the step 1 settings: one of the selected countries, the language, one of the selected media (none selected: narratives without media). Shared by the Type sections and the search, so every Sub Type offered finds narratives.
    private static String getSettingsCondition(DisclaimerCriteria criteria, Map<String, Object> binds) {
        binds.put('countries', criteria.countries);
        binds.put('language', criteria.language);
        String mediaCondition = ' AND Media__c = null';
        if (!criteria.media.isEmpty()) {
            mediaCondition = ' AND Media__c IN :media';
            binds.put('media', criteria.media);
        }
        return 'Country__c IN :countries AND Language__c = :language' + mediaCondition;
    }

    // Default narratives: one of the selected countries or no country (used by every country), in the selected language, whatever the media, products and Sub Types.
    private static String getDefaultCondition(DisclaimerCriteria criteria, Set<String> defaultTypes, Map<String, Object> binds) {
        binds.put('defaultTypes', defaultTypes);
        binds.put('countries', criteria.countries);
        binds.put('language', criteria.language);
        return 'Type__c IN :defaultTypes AND (Country__c IN :countries OR Country__c = null) AND Language__c = :language';
    }

    // Labels of the selected countries separated by ', ' (the value itself when it is no longer a picklist value).
    private static String getCountryLabels(List<String> countries) {
        Map<String, String> labelByValue = new Map<String, String>();
        for (Schema.PicklistEntry entry : Narrative__c.Country__c.getDescribe().getPicklistValues()) labelByValue.put(entry.getValue(), entry.getLabel());
        List<String> labels = new List<String>();
        for (String country : countries) labels.add(labelByValue.get(country) ?? country);
        return String.join(labels, ', ');
    }

    // Active entries of a picklist by lower-case value.
    private static Map<String, Schema.PicklistEntry> getActiveEntryByValue(List<Schema.PicklistEntry> entries) {
        Map<String, Schema.PicklistEntry> entryByValue = new Map<String, Schema.PicklistEntry>();
        for (Schema.PicklistEntry entry : entries) {
            if (entry.isActive()) entryByValue.put(entry.getValue().toLowerCase(), entry);
        }
        return entryByValue;
    }

    // Active values of a picklist field, in picklist order.
    private static List<Option> getPicklistOptions(Schema.SObjectField field) {
        List<Option> options = new List<Option>();
        for (Schema.PicklistEntry entry : field.getDescribe().getPicklistValues()) {
            if (entry.isActive()) options.add(new Option(entry.getLabel(), entry.getValue()));
        }
        return options;
    }

    // Types each given active Sub Type is valid for, decoded from its dependency bitmap (validFor: one bit per Type, in Type picklist order, most significant bit first).
    private static Map<String, Set<String>> getValidTypesBySubType(Set<String> subTypes) {
        Map<String, Set<String>> validTypesBySubType = new Map<String, Set<String>>();
        for (Schema.PicklistEntry subType : SUB_TYPE_ENTRIES) {
            if (!subType.isActive() || !subTypes.contains(subType.getValue())) continue;
            String validFor = (String) ((Map<String, Object>) JSON.deserializeUntyped(JSON.serialize(subType))).get('validFor');
            String bits = String.isBlank(validFor) ? '' : EncodingUtil.convertToHex(EncodingUtil.base64Decode(validFor));
            Set<String> validTypes = new Set<String>();
            for (Integer index = 0; index < TYPE_ENTRIES.size(); index++) {
                if (isBitSet(bits, index)) validTypes.add(TYPE_ENTRIES[index].getValue());
            }
            validTypesBySubType.put(subType.getValue(), validTypes);
        }
        return validTypesBySubType;
    }

    // Bit at the given index of a hexadecimal string, 4 bits per digit, most significant bit first.
    private static Boolean isBitSet(String hex, Integer index) {
        Integer digitIndex = index / 4;
        if (digitIndex >= hex.length()) return false;
        Integer digit = HEX_DIGITS.indexOf(hex.substring(digitIndex, digitIndex + 1));
        return (digit & (8 >> Math.mod(index, 4))) != 0;
    }

    // One section per Selection setting whose Type is used, in setting order, with its used Sub Types that are active and valid for it, in picklist order; label from the setting, otherwise the Type's. A Type without such Sub Type gets no section.
    private static List<TypeSection> buildTypeSections(Map<String, Set<String>> usedSubTypesByType, Map<String, Set<String>> validTypesBySubType) {
        List<TypeSection> sections = new List<TypeSection>();
        for (DisclaimerTypeSetting__mdt setting : getTypeSettings()) {
            Schema.PicklistEntry typeEntry = getTypeEntry(setting);
            if (setting.SearchBehavior__c != SELECTION_BEHAVIOR || typeEntry == null || !usedSubTypesByType.containsKey(typeEntry.getValue())) continue;
            Set<String> usedSubTypes = usedSubTypesByType.get(typeEntry.getValue());
            TypeSection section = new TypeSection(String.isBlank(setting.Label__c) ? typeEntry.getLabel() : setting.Label__c, typeEntry.getValue(), setting.FilterType__c ?? DUAL_COLUMN_FILTER);
            for (Schema.PicklistEntry subType : SUB_TYPE_ENTRIES) {
                Set<String> validTypes = validTypesBySubType.get(subType.getValue());
                if (usedSubTypes.contains(subType.getValue()) && validTypes != null && validTypes.contains(typeEntry.getValue())) section.options.add(new Option(subType.getLabel(), subType.getValue()));
            }
            if (!section.options.isEmpty()) sections.add(section);
        }
        return sections;
    }

    private static NarrativeBucket buildBucket(List<Narrative__c> narratives) {
        NarrativeBucket bucket = new NarrativeBucket();
        List<String> contentParts = new List<String>();
        for (Narrative__c n : narratives) {
            if (String.isNotBlank(n.Content__c)) {
                contentParts.add(n.Content__c);
            }
            bucket.narrativeIds.add(n.Id);
        }
        bucket.content    = String.join(contentParts, '\n\n');
        bucket.matchCount = narratives.size();
        return bucket;
    }

    // ────────────────────────────────────── WRAPPERS ──────────────────────────────────────
    public class BuilderOptions {
        @AuraEnabled public Id footnoteRecordTypeId { get; set; }
        @AuraEnabled public Id endDisclaimerRecordTypeId { get; set; }
        @AuraEnabled public List<Option> countries { get; set; }
        @AuraEnabled public List<Option> languages { get; set; }
        @AuraEnabled public List<Option> media { get; set; }
        @AuraEnabled public List<Option> products { get; set; }
        public BuilderOptions() {
            this.products = new List<Option>();
        }
    }

    public class ContentOptions {
        @AuraEnabled public List<TypeSection> footnote { get; set; }
        @AuraEnabled public List<TypeSection> endDisclaimer { get; set; }
    }

    public class TypeSection {
        @AuraEnabled public String label { get; set; }
        @AuraEnabled public String typeName { get; set; }
        @AuraEnabled public String filterType { get; set; }
        @AuraEnabled public List<Option> options { get; set; }
        public TypeSection(String label, String typeName, String filterType) {
            this.label      = label;
            this.typeName   = typeName;
            this.filterType = filterType;
            this.options    = new List<Option>();
        }
    }

    public class Option {
        @AuraEnabled public String label { get; set; }
        @AuraEnabled public String value { get; set; }
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    public class DisclaimerCriteria {
        @AuraEnabled public List<String> products { get; set; }
        @AuraEnabled public Map<String, List<String>> subTypesByType { get; set; }
        @AuraEnabled public List<String> media { get; set; }
        @AuraEnabled public List<String> countries { get; set; }
        @AuraEnabled public String language { get; set; }
        @AuraEnabled public Id recordTypeId { get; set; }
    }

    public class NarrativeSearchResult {
        @AuraEnabled public NarrativeBucket footnote { get; set; }
        @AuraEnabled public NarrativeBucket endDisclaimer { get; set; }
        public NarrativeSearchResult() {
            this.footnote      = new NarrativeBucket();
            this.endDisclaimer = new NarrativeBucket();
        }
    }

    public class NarrativeBucket {
        @AuraEnabled public String content { get; set; }
        @AuraEnabled public List<String> narrativeIds { get; set; }
        @AuraEnabled public Integer matchCount { get; set; }
        public NarrativeBucket() {
            this.content      = '';
            this.narrativeIds = new List<String>();
            this.matchCount   = 0;
        }
    }
}