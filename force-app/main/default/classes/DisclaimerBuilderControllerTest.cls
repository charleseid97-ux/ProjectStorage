/** ──────────────────────────────────────
 * @description Test class for the Disclaimer Builder: builder options (record types, Country / Language / Media from the describe, valid products),
 *              Type sections offered per record type for the step 1 settings (in-memory DisclaimerTypeSetting__mdt: Selection Types only, in setting order, label override, filter type,
 *              Sub Types used by matching narratives, language and no media filters, Type without setting left out),
 *              narrative search (one branch per Selection Type with selected Sub Types, several countries,
 *              Logical Rule narratives found with the same filters then kept by their rule for 0, 1 and several products, Default narratives of the selected countries or without country
 *              in the selected language whatever the media, End Disclaimer record type only, Footnote / End Disclaimer bucketing, no searchable Type, invalid rule error),
 *              Logical Rules on in-memory narratives and DisclaimerLogicalRule__mdt (number of products, products, narrative product,
 *              Condition Scopes: narrative, at least one / all products, at least one / all valid share classes, parents through lookups, unknown rule,
 *              queries made, invalid conditions and scope), and the Disclaimer__c + DisclaimerDetail__c creation (country labels).
 *              Runs with the DisclaimerBuilderPermissions permission set: the narrative search is in user mode.
 * @author Charles EID
 * @covers DisclaimerBuilderController   100%   [04-12-26]
 * @covers DisclaimerLogicalRules   100%   [04-12-26]
 * @lastModifiedBy Charles EID   [04-12-26]
 ────────────────────────────────────── */
@IsTest
private with sharing class DisclaimerBuilderControllerTest {

    private static final String PERMISSION_SET = 'DisclaimerBuilderPermissions';
    private static final String SICAV_PRODUCT = 'TSTSICAV';
    private static final String FCP_PRODUCT = 'TSTFCP';
    private static final String INVALID_PRODUCT = 'TSTINVALID';
    private static final String COUNTRY = 'BE';
    private static final String OTHER_COUNTRY = 'AT';
    private static final String LANGUAGE = 'French';
    private static final String OTHER_LANGUAGE = 'English';
    private static final String MEDIA = 'Website';
    private static final String CONTENT_TYPE = 'Content';
    private static final String SOURCE_TYPE = 'Source';
    private static final String LOGICAL_RULE_TYPE = 'Logical Rule';
    private static final String DEFAULT_TYPE = 'Default';
    private static final String SOURCE_LABEL = 'Sources';
    private static final String MULTIPICKLIST_FILTER = 'Multipicklist';
    private static final Set<String> RULE_TYPES = new Set<String>{ LOGICAL_RULE_TYPE };
    // Logical Rule Sub Types = DeveloperNames of the rules: active values of the restricted picklist (CMD_* first), so the test runs in every org
    private static final List<String> RULE_SUB_TYPES = getRuleSubTypes();
    private static final String SICAV_RULE = RULE_SUB_TYPES[0];
    private static final String MULTIPLE_RULE = RULE_SUB_TYPES[1];
    private static final String NO_PRODUCT_RULE = RULE_SUB_TYPES[2];
    private static final String PARENT_RULE = RULE_SUB_TYPES[3];
    private static final String UNKNOWN_RULE = RULE_SUB_TYPES[4];
    // Conditions written on their scope's object: product, share class (its product through Fund__r), narrative
    private static final String SICAV_CONDITION = 'ISPICKVAL(LegalForm__c, "SICAV")';
    private static final String SHARE_CLASS_A_CONDITION = 'ISPICKVAL(Type__c, "A")';
    private static final String SHARE_CLASS_A_OF_SICAV_CHILD_CONDITION = 'ISPICKVAL(Type__c, "A") && ISPICKVAL(Fund__r.ParentProduct__r.LegalForm__c, "SICAV")';
    private static final String NARRATIVE_CONDITION = 'ISPICKVAL(Country__c, "BE") && RecordType.DeveloperName = "FootnoteDisclaimer"';

    @TestSetup
    static void makeData() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<PermissionSet> permissionSets = [SELECT Id FROM PermissionSet WHERE Name = :PERMISSION_SET];
            List<PermissionSetAssignment> assignments = [SELECT Id FROM PermissionSetAssignment WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSet.Name = :PERMISSION_SET];
            if (assignments.isEmpty()) insert new PermissionSetAssignment(AssigneeId = UserInfo.getUserId(), PermissionSetId = permissionSets[0].Id);
        }

        Product__c sicav = new Product__c(Name = SICAV_PRODUCT, InternalShortName__c = SICAV_PRODUCT, ProductName__c = 'Test SICAV', LegalForm__c = 'SICAV', Validity__c = true);
        insert sicav;
        Product__c fcp = new Product__c(Name = FCP_PRODUCT, InternalShortName__c = FCP_PRODUCT, ProductName__c = 'Test FCP', LegalForm__c = 'FCP', Validity__c = true, ParentProduct__c = sicav.Id);
        insert new List<Product__c>{
            fcp,
            new Product__c(Name = INVALID_PRODUCT, InternalShortName__c = INVALID_PRODUCT, ProductName__c = 'Test Invalid', Validity__c = false)
        };
        // The SICAV's only A share class is not valid: share class rules ignore it
        insert new List<Share_Class__c>{
            new Share_Class__c(Name = 'TST SICAV AW', Fund__c = sicav.Id, Type__c = 'AW', Validity__c = true),
            new Share_Class__c(Name = 'TST SICAV A closed', Fund__c = sicav.Id, Type__c = 'A', Validity__c = false),
            new Share_Class__c(Name = 'TST FCP A', Fund__c = fcp.Id, Type__c = 'A', Validity__c = true)
        };

        String footnote = DisclaimerBuilderController.FOOTNOTE_RECORD_TYPE;
        String endDisclaimer = DisclaimerBuilderController.END_DISCLAIMER_RECORD_TYPE;
        Narrative__c fcpNarrative = narrative('Footnote FCP parent rule', footnote, LOGICAL_RULE_TYPE, PARENT_RULE, LANGUAGE);
        fcpNarrative.Product__c = fcp.Id;
        // Default narratives in English, without media: one for every country, one for Austria
        Narrative__c anyCountryDefault = narrative('End Default A any country', endDisclaimer, DEFAULT_TYPE, null, OTHER_LANGUAGE);
        anyCountryDefault.Country__c = null;
        anyCountryDefault.Media__c = null;
        Narrative__c austriaDefault = narrative('End Default B Austria', endDisclaimer, DEFAULT_TYPE, null, OTHER_LANGUAGE);
        austriaDefault.Country__c = OTHER_COUNTRY;
        austriaDefault.Media__c = null;
        insert new List<Narrative__c>{
            narrative('Footnote Performance', footnote, CONTENT_TYPE, 'Performance', LANGUAGE),
            narrative('Footnote Risk Scale', footnote, CONTENT_TYPE, 'Risk Scale', LANGUAGE),
            narrative('Footnote Performance English', footnote, CONTENT_TYPE, 'Performance', OTHER_LANGUAGE),
            narrative('Footnote MSCI', footnote, SOURCE_TYPE, 'MSCI', LANGUAGE),
            narrative('End MSCI', endDisclaimer, SOURCE_TYPE, 'MSCI', LANGUAGE),
            narrative('Footnote SICAV rule', footnote, LOGICAL_RULE_TYPE, SICAV_RULE, LANGUAGE),
            narrative('Footnote SICAV rule English', footnote, LOGICAL_RULE_TYPE, SICAV_RULE, OTHER_LANGUAGE),
            narrative('Footnote multiple rule', footnote, LOGICAL_RULE_TYPE, MULTIPLE_RULE, LANGUAGE),
            narrative('Footnote no product rule', footnote, LOGICAL_RULE_TYPE, NO_PRODUCT_RULE, LANGUAGE),
            narrative('Footnote unknown rule', footnote, LOGICAL_RULE_TYPE, UNKNOWN_RULE, LANGUAGE),
            fcpNarrative,
            anyCountryDefault,
            austriaDefault
        };
    }

    @IsTest
    static void testGetBuilderOptions() {
        Test.startTest();

        DisclaimerBuilderController.BuilderOptions options = DisclaimerBuilderController.getBuilderOptions();

        Test.stopTest();

        Map<String, Schema.RecordTypeInfo> recordTypeByName = Schema.SObjectType.Narrative__c.getRecordTypeInfosByDeveloperName();
        Assert.areEqual(recordTypeByName.get(DisclaimerBuilderController.FOOTNOTE_RECORD_TYPE).getRecordTypeId(), options.footnoteRecordTypeId);
        Assert.areEqual(recordTypeByName.get(DisclaimerBuilderController.END_DISCLAIMER_RECORD_TYPE).getRecordTypeId(), options.endDisclaimerRecordTypeId);
        Assert.isTrue(optionValues(options.countries).contains(COUNTRY) && optionValues(options.languages).contains(LANGUAGE) && optionValues(options.media).contains(MEDIA), 'Step 1 options are the active values of the field describe');
        Map<String, String> labelByValue = new Map<String, String>();
        for (DisclaimerBuilderController.Option option : options.products) labelByValue.put(option.value, option.label);
        Assert.areEqual(SICAV_PRODUCT + ' - Test SICAV', labelByValue.get(SICAV_PRODUCT), 'Valid product labelled "Internal Short Name - Product Name"');
        Assert.isFalse(labelByValue.containsKey(INVALID_PRODUCT), 'Products with Validity__c unticked are not offered');
    }

    @IsTest
    static void testSearchNarratives() {
        DisclaimerLogicalRules.rules = new List<DisclaimerLogicalRule__mdt>{
            rule(SICAV_RULE, null, null, SICAV_CONDITION, DisclaimerLogicalRules.AT_LEAST_ONE_PRODUCT),
            rule(MULTIPLE_RULE, DisclaimerLogicalRules.MULTIPLE_PRODUCTS, null, null, null),
            rule(NO_PRODUCT_RULE, DisclaimerLogicalRules.NO_PRODUCT, null, NARRATIVE_CONDITION, DisclaimerLogicalRules.NARRATIVE_SCOPE),
            rule(PARENT_RULE, null, null, SHARE_CLASS_A_OF_SICAV_CHILD_CONDITION, DisclaimerLogicalRules.AT_LEAST_ONE_SHARE_CLASS)
        };
        // Source before Content (the picklist order is the other way round), Source relabelled
        List<DisclaimerTypeSetting__mdt> settings = new List<DisclaimerTypeSetting__mdt>{
            setting(SOURCE_TYPE, DisclaimerBuilderController.SELECTION_BEHAVIOR, null, SOURCE_LABEL),
            setting(CONTENT_TYPE, DisclaimerBuilderController.SELECTION_BEHAVIOR, MULTIPICKLIST_FILTER, null),
            setting(LOGICAL_RULE_TYPE, DisclaimerBuilderController.LOGICAL_RULE_BEHAVIOR, null, null),
            setting(DEFAULT_TYPE, DisclaimerBuilderController.DEFAULT_BEHAVIOR, null, null)
        };
        DisclaimerBuilderController.typeSettings = settings;
        Map<String, List<String>> subTypesByType = new Map<String, List<String>>{
            CONTENT_TYPE => new List<String>{ 'Performance' },
            SOURCE_TYPE => new List<String>{ 'MSCI' },
            LOGICAL_RULE_TYPE => new List<String>{ MULTIPLE_RULE }
        };
        Map<String, List<String>> noType = new Map<String, List<String>>();
        DisclaimerBuilderController.DisclaimerCriteria otherLanguage = criteria(new List<String>(), noType);
        otherLanguage.language = OTHER_LANGUAGE;
        DisclaimerBuilderController.DisclaimerCriteria noMedia = criteria(new List<String>(), noType);
        noMedia.media = new List<String>();
        DisclaimerBuilderController.DisclaimerCriteria severalCountries = criteria(new List<String>(), noType);
        severalCountries.countries = new List<String>{ COUNTRY, OTHER_COUNTRY };
        severalCountries.language = OTHER_LANGUAGE;
        DisclaimerBuilderController.DisclaimerCriteria footnoteTab = criteria(new List<String>(), noType);
        footnoteTab.countries = severalCountries.countries;
        footnoteTab.language = OTHER_LANGUAGE;
        footnoteTab.recordTypeId = Schema.SObjectType.Narrative__c.getRecordTypeInfosByDeveloperName().get(DisclaimerBuilderController.FOOTNOTE_RECORD_TYPE).getRecordTypeId();
        DisclaimerBuilderController.ContentOptions contentOptions;
        DisclaimerBuilderController.ContentOptions otherLanguageOptions;
        DisclaimerBuilderController.ContentOptions noMediaOptions;
        DisclaimerBuilderController.ContentOptions contentOnlyOptions;
        DisclaimerBuilderController.NarrativeSearchResult oneProduct;
        DisclaimerBuilderController.NarrativeSearchResult noProduct;
        DisclaimerBuilderController.NarrativeSearchResult twoProducts;
        DisclaimerBuilderController.NarrativeSearchResult englishBelgium;
        DisclaimerBuilderController.NarrativeSearchResult englishSeveralCountries;
        DisclaimerBuilderController.NarrativeSearchResult englishFootnoteTab;
        DisclaimerBuilderController.NarrativeSearchResult noSearchableType;
        String error;

        Test.startTest();

        System.runAs(builderUser()) {
            contentOptions = DisclaimerBuilderController.getContentOptions(JSON.serialize(criteria(new List<String>(), noType)));
            otherLanguageOptions = DisclaimerBuilderController.getContentOptions(JSON.serialize(otherLanguage));
            noMediaOptions = DisclaimerBuilderController.getContentOptions(JSON.serialize(noMedia));
            oneProduct = DisclaimerBuilderController.searchNarratives(JSON.serialize(criteria(new List<String>{ SICAV_PRODUCT }, subTypesByType)));
            noProduct = DisclaimerBuilderController.searchNarratives(JSON.serialize(criteria(new List<String>(), noType)));
            twoProducts = DisclaimerBuilderController.searchNarratives(JSON.serialize(criteria(new List<String>{ SICAV_PRODUCT, FCP_PRODUCT }, noType)));
            englishBelgium = DisclaimerBuilderController.searchNarratives(JSON.serialize(otherLanguage));
            englishSeveralCountries = DisclaimerBuilderController.searchNarratives(JSON.serialize(severalCountries));
            englishFootnoteTab = DisclaimerBuilderController.searchNarratives(JSON.serialize(footnoteTab));
            DisclaimerBuilderController.typeSettings = new List<DisclaimerTypeSetting__mdt>{ settings[1] };
            contentOnlyOptions = DisclaimerBuilderController.getContentOptions(JSON.serialize(criteria(new List<String>(), noType)));
            DisclaimerBuilderController.typeSettings = new List<DisclaimerTypeSetting__mdt>();
            noSearchableType = DisclaimerBuilderController.searchNarratives(JSON.serialize(criteria(new List<String>{ SICAV_PRODUCT }, subTypesByType)));
            DisclaimerBuilderController.typeSettings = settings;
            DisclaimerLogicalRules.rules.add(rule(UNKNOWN_RULE, null, null, 'ISPICKVAL(LegalForm__c', null));
            try {
                DisclaimerBuilderController.searchNarratives(JSON.serialize(criteria(new List<String>{ SICAV_PRODUCT }, noType)));
            }
            catch (AuraHandledException e) {
                error = e.getMessage();
            }
        }

        Test.stopTest();

        Assert.areEqual(new List<String>{ SOURCE_LABEL + ':' + SOURCE_TYPE + ':' + DisclaimerBuilderController.DUAL_COLUMN_FILTER, CONTENT_TYPE + ':' + CONTENT_TYPE + ':' + MULTIPICKLIST_FILTER }, sectionKeys(contentOptions.footnote),
            'Sections in setting order, with the setting label (else the Type label) and filter type (empty = Dual-column)');
        Assert.areEqual(new Map<String, Set<String>>{ CONTENT_TYPE => new Set<String>{ 'Performance', 'Risk Scale' }, SOURCE_TYPE => new Set<String>{ 'MSCI' } }, subTypesByTypeName(contentOptions.footnote),
            'Footnote: the Sub Types used by its French narratives, the Logical Rule ones left out');
        Assert.areEqual(new Map<String, Set<String>>{ SOURCE_TYPE => new Set<String>{ 'MSCI' } }, subTypesByTypeName(contentOptions.endDisclaimer), 'End Disclaimer: its own record type only');
        Assert.areEqual(new Map<String, Set<String>>{ CONTENT_TYPE => new Set<String>{ 'Performance' } }, subTypesByTypeName(otherLanguageOptions.footnote), 'English: only the Sub Types of the English narratives');
        Assert.isTrue(otherLanguageOptions.endDisclaimer.isEmpty() && noMediaOptions.footnote.isEmpty() && noMediaOptions.endDisclaimer.isEmpty(),
            'No section without matching narrative (no media selected: narratives without media only), and none for the Default Type');
        Assert.areEqual(new Map<String, Set<String>>{ CONTENT_TYPE => new Set<String>{ 'Performance', 'Risk Scale' } }, subTypesByTypeName(contentOnlyOptions.footnote), 'A Type without setting gets no section');
        Assert.isTrue(contentOnlyOptions.endDisclaimer.isEmpty());
        Assert.areEqual('Footnote MSCI\n\nFootnote Performance\n\nFootnote SICAV rule', oneProduct.footnote.content,
            'Selected Sub Types + SICAV rule; the multiple rule (1 product), the FCP narrative (FCP not selected), the unknown rule and the Logical Rule key sent by the client are left out');
        Assert.areEqual('End MSCI', oneProduct.endDisclaimer.content, 'The no product rule fails with 1 product; the English Default narratives are left out in French');
        Assert.areEqual('End Default A any country', englishBelgium.endDisclaimer.content, 'Default: the narrative without country, not the Austrian one, whatever the media');
        Assert.areEqual(0, englishBelgium.footnote.matchCount, 'The English SICAV rule fails without product');
        Assert.areEqual('End Default A any country\n\nEnd Default B Austria', englishSeveralCountries.endDisclaimer.content, 'Default: the narrative without country and the one of a selected country');
        Assert.areEqual(0, englishFootnoteTab.footnote.matchCount + englishFootnoteTab.endDisclaimer.matchCount, 'The Default narratives are End Disclaimer ones: the Footnote tab never gets them');
        Assert.areEqual(0, noSearchableType.footnote.matchCount + noSearchableType.endDisclaimer.matchCount, 'No Type setting: nothing is searched');
        Assert.areEqual('Footnote no product rule', noProduct.footnote.content,
            'No product: the 0 rule passes, its condition read on the narrative; product and share class conditions never pass, the FCP narrative needs its product');
        Assert.areEqual(0, noProduct.endDisclaimer.matchCount);
        Assert.areEqual(3, twoProducts.footnote.matchCount, 'SICAV rule (one SICAV), multiple rule, FCP narrative (FCP selected, its valid A share class belongs to a SICAV child)');
        Assert.isTrue(twoProducts.footnote.content.contains('Footnote FCP parent rule'));
        Assert.areEqual(0, twoProducts.endDisclaimer.matchCount);
        Assert.isTrue(error != null && error.contains(UNKNOWN_RULE), 'An invalid rule stops the search with its name');
    }

    @IsTest
    static void testLogicalRules() {
        DisclaimerLogicalRules.rules = new List<DisclaimerLogicalRule__mdt>{
            rule('NoProduct', DisclaimerLogicalRules.NO_PRODUCT, null, null, null),
            rule('OneProduct', DisclaimerLogicalRules.ONE_PRODUCT, null, null, null),
            rule('MultipleProducts', DisclaimerLogicalRules.MULTIPLE_PRODUCTS, null, null, null),
            rule('ListedFcp', null, 'OTHER; ' + FCP_PRODUCT, null, null),
            rule('AnySicav', null, null, SICAV_CONDITION, DisclaimerLogicalRules.AT_LEAST_ONE_PRODUCT),
            rule('AllSicav', null, null, SICAV_CONDITION, null),
            rule('ParentSicav', null, null, 'ISPICKVAL(ParentProduct__r.LegalForm__c, "SICAV")', DisclaimerLogicalRules.AT_LEAST_ONE_PRODUCT),
            rule('BelgianNarrative', null, null, 'ISPICKVAL(Country__c, "BE")', DisclaimerLogicalRules.NARRATIVE_SCOPE),
            rule('AnyShareClassA', null, null, SHARE_CLASS_A_CONDITION, DisclaimerLogicalRules.AT_LEAST_ONE_SHARE_CLASS),
            rule('AllSicavShareClasses', null, null, 'ISPICKVAL(Fund__r.LegalForm__c, "SICAV")', DisclaimerLogicalRules.ALL_SHARE_CLASSES)
        };
        Id fcpId = [SELECT Id FROM Product__c WHERE InternalShortName__c = :FCP_PRODUCT].Id;
        List<Narrative__c> narratives = new List<Narrative__c>{ new Narrative__c(Name = 'Not a rule', Type__c = CONTENT_TYPE, SubType__c = 'Performance') };
        for (DisclaimerLogicalRule__mdt rule : DisclaimerLogicalRules.rules) {
            narratives.add(new Narrative__c(Name = rule.DeveloperName, Type__c = LOGICAL_RULE_TYPE, SubType__c = rule.DeveloperName, Country__c = COUNTRY));
        }
        narratives.add(new Narrative__c(Name = 'FcpNarrative', Type__c = LOGICAL_RULE_TYPE, SubType__c = 'belgiannarrative', Country__c = COUNTRY, Product__c = fcpId));
        narratives.add(new Narrative__c(Name = 'Unknown', Type__c = LOGICAL_RULE_TYPE, SubType__c = 'Unknown'));
        narratives.add(new Narrative__c(Name = 'Blank', Type__c = LOGICAL_RULE_TYPE));
        List<Narrative__c> withoutRules = new List<Narrative__c>{ narratives[0] };

        Test.startTest();

        Integer queries = Limits.getQueries();
        List<String> noProduct = names(DisclaimerLogicalRules.filter(narratives, null, RULE_TYPES));
        Integer noProductQueries = Limits.getQueries() - queries;
        List<String> sicav = names(DisclaimerLogicalRules.filter(narratives, new List<String>{ SICAV_PRODUCT }, RULE_TYPES));
        queries = Limits.getQueries();
        List<String> sicavAndFcp = names(DisclaimerLogicalRules.filter(narratives, new List<String>{ SICAV_PRODUCT, FCP_PRODUCT }, RULE_TYPES));
        Integer sicavAndFcpQueries = Limits.getQueries() - queries;
        List<Narrative__c> unchanged = DisclaimerLogicalRules.filter(withoutRules, new List<String>{ SICAV_PRODUCT }, RULE_TYPES);
        String syntaxError = getRuleError('ISPICKVAL(LegalForm__c', null);
        String hopsError = getRuleError('ParentProduct__r.ParentProduct__r.ParentProduct__r.ParentProduct__r.ParentProduct__r.Name = "x"', DisclaimerLogicalRules.ALL_PRODUCTS);
        String narrativeFieldError = getRuleError('ISPICKVAL(LegalForm__c, "SICAV")', DisclaimerLogicalRules.NARRATIVE_SCOPE);
        String scopeError = getRuleError('TRUE', 'Unknown scope');

        Test.stopTest();

        Assert.areEqual(new List<String>{ 'Not a rule', 'NoProduct', 'BelgianNarrative' }, noProduct,
            'No product: the 0 rule and the narrative condition; product and share class conditions fail, the FCP narrative needs its product');
        Assert.areEqual(0, noProductQueries, 'Rules given, no product and no narrative Id: nothing to query');
        Assert.areEqual(new List<String>{ 'Not a rule', 'OneProduct', 'AnySicav', 'AllSicav', 'BelgianNarrative', 'AllSicavShareClasses' }, sicav,
            'The SICAV has no SICAV parent; its A share class is not valid, so only its AW share class is read');
        Assert.areEqual(new List<String>{ 'Not a rule', 'MultipleProducts', 'ListedFcp', 'AnySicav', 'ParentSicav', 'BelgianNarrative', 'AnyShareClassA', 'FcpNarrative' }, sicavAndFcp,
            'AllSicav fails on the FCP (blank scope = all products), AllSicavShareClasses on the FCP share class; the narrative of the FCP passes once the FCP is selected');
        Assert.areEqual(2, sicavAndFcpQueries, 'One query for the selected products and one for their share classes, whatever the number of rules');
        Assert.areEqual(withoutRules, unchanged, 'Without Logical Rule narrative the list is returned as is');
        Assert.isTrue(syntaxError != null && syntaxError.startsWith('TestErrorRule: '), 'Invalid formula reported with the rule name: ' + syntaxError);
        Assert.isTrue(hopsError != null && hopsError.contains('more than the 4 allowed'), 'Paths limited to 4 lookups: ' + hopsError);
        Assert.isTrue(narrativeFieldError != null && narrativeFieldError.contains('LegalForm__c'), 'A Narrative condition is read on the narrative, which has no LegalForm__c: ' + narrativeFieldError);
        Assert.isTrue(scopeError != null && scopeError.contains('unknown Condition Scope Unknown scope'), 'A scope without object is reported: ' + scopeError);
    }

    @IsTest
    static void testBuildDisclaimer() {
        // Rules and Type settings queried from the custom metadata (none expected for the test Sub Types outside tests; nothing asserted on the search result)
        DisclaimerLogicalRules.rules = null;
        DisclaimerBuilderController.typeSettings = null;
        Map<String, List<String>> subTypesByType = new Map<String, List<String>>{ CONTENT_TYPE => new List<String>{ 'Performance' } };
        DisclaimerBuilderController.DisclaimerCriteria criteria = criteria(new List<String>{ SICAV_PRODUCT }, subTypesByType);
        criteria.countries = new List<String>{ COUNTRY, OTHER_COUNTRY };
        String criteriaJson = JSON.serialize(criteria);
        Map<String, String> countryLabelByValue = new Map<String, String>();
        for (Schema.PicklistEntry entry : Narrative__c.Country__c.getDescribe().getPicklistValues()) countryLabelByValue.put(entry.getValue(), entry.getLabel());
        Id disclaimerId;

        Test.startTest();

        System.runAs(builderUser()) {
            DisclaimerBuilderController.NarrativeSearchResult preview = DisclaimerBuilderController.searchNarratives(criteriaJson);
            disclaimerId = DisclaimerBuilderController.buildDisclaimer(criteriaJson, JSON.serialize(preview));
        }

        Test.stopTest();

        Disclaimer__c disclaimer = [SELECT SelectedProducts__c, SelectedTypesAndSubtypes__c, SelectedCountry__c, (SELECT Type__c, Content__c FROM DisclaimerDetails__r) FROM Disclaimer__c WHERE Id = :disclaimerId];
        Assert.areEqual(SICAV_PRODUCT, disclaimer.SelectedProducts__c);
        Assert.areEqual(countryLabelByValue.get(COUNTRY) + ', ' + countryLabelByValue.get(OTHER_COUNTRY), disclaimer.SelectedCountry__c, 'Selected countries stored by label');
        Assert.areEqual(JSON.serialize(subTypesByType), JSON.serialize(JSON.deserialize(disclaimer.SelectedTypesAndSubtypes__c, Map<String, List<String>>.class)), 'Types and Sub Types stored as JSON');
        Assert.areEqual(2, disclaimer.DisclaimerDetails__r.size(), 'One Footnote and one End Disclaimer detail');
    }

    // Running user reloaded in a runAs block, so the permission set assigned in makeData applies to the user-mode search.
    private static User builderUser() {
        return new User(Id = UserInfo.getUserId());
    }

    // Error message of a Logical Rule narrative whose single rule holds the given condition and scope.
    private static String getRuleError(String condition, String scope) {
        DisclaimerLogicalRules.rules = new List<DisclaimerLogicalRule__mdt>{ rule('TestErrorRule', null, null, condition, scope) };
        try {
            DisclaimerLogicalRules.filter(new List<Narrative__c>{ new Narrative__c(Type__c = LOGICAL_RULE_TYPE, SubType__c = 'TestErrorRule') }, new List<String>{ SICAV_PRODUCT }, RULE_TYPES);
        }
        catch (DisclaimerLogicalRules.LogicalRuleException e) {
            return e.getMessage();
        }
        return null;
    }

    // 5 active Sub Types usable as DeveloperNames, not used by the other test narratives, CMD_* (the Logical Rule values) first
    private static List<String> getRuleSubTypes() {
        List<String> cmdValues = new List<String>();
        List<String> otherValues = new List<String>();
        Set<String> usedValues = new Set<String>{ 'Performance', 'Risk Scale', 'MSCI' };
        for (Schema.PicklistEntry entry : Narrative__c.SubType__c.getDescribe().getPicklistValues()) {
            String value = entry.getValue();
            if (!entry.isActive() || usedValues.contains(value) || !Pattern.matches('[A-Za-z][A-Za-z0-9_]*', value)) continue;
            if (value.startsWith('CMD_')) cmdValues.add(value);
            else otherValues.add(value);
        }
        cmdValues.addAll(otherValues);
        return cmdValues;
    }

    private static Set<String> optionValues(List<DisclaimerBuilderController.Option> options) {
        Set<String> values = new Set<String>();
        for (DisclaimerBuilderController.Option option : options) values.add(option.value);
        return values;
    }

    // Type => Sub Type values of the sections offered to a tab
    private static Map<String, Set<String>> subTypesByTypeName(List<DisclaimerBuilderController.TypeSection> sections) {
        Map<String, Set<String>> subTypesByTypeName = new Map<String, Set<String>>();
        for (DisclaimerBuilderController.TypeSection section : sections) subTypesByTypeName.put(section.typeName, optionValues(section.options));
        return subTypesByTypeName;
    }

    // "Label:Type:Filter Type" of each section offered to a tab, in their order
    private static List<String> sectionKeys(List<DisclaimerBuilderController.TypeSection> sections) {
        List<String> keys = new List<String>();
        for (DisclaimerBuilderController.TypeSection section : sections) keys.add(section.label + ':' + section.typeName + ':' + section.filterType);
        return keys;
    }

    private static List<String> names(List<Narrative__c> narratives) {
        List<String> result = new List<String>();
        for (Narrative__c narrative : narratives) result.add(narrative.Name);
        return result;
    }

    private static DisclaimerBuilderController.DisclaimerCriteria criteria(List<String> products, Map<String, List<String>> subTypesByType) {
        DisclaimerBuilderController.DisclaimerCriteria criteria = new DisclaimerBuilderController.DisclaimerCriteria();
        criteria.products = products;
        criteria.subTypesByType = subTypesByType;
        criteria.media = new List<String>{ MEDIA };
        criteria.countries = new List<String>{ COUNTRY };
        criteria.language = LANGUAGE;
        return criteria;
    }

    // In-memory Type setting (active, the query filters on IsActive__c)
    private static DisclaimerTypeSetting__mdt setting(String typeName, String behavior, String filterType, String label) {
        return new DisclaimerTypeSetting__mdt(Type__c = typeName, SearchBehavior__c = behavior, FilterType__c = filterType, Label__c = label, IsActive__c = true);
    }

    private static DisclaimerLogicalRule__mdt rule(String developerName, String numberOfProducts, String products, String condition, String scope) {
        return new DisclaimerLogicalRule__mdt(DeveloperName = developerName, NumberOfProducts__c = numberOfProducts, Products__c = products, Condition__c = condition, ConditionScope__c = scope);
    }

    private static Narrative__c narrative(String name, String recordType, String type, String subType, String language) {
        return new Narrative__c(
            Name           = name,
            RecordTypeId   = Schema.SObjectType.Narrative__c.getRecordTypeInfosByDeveloperName().get(recordType).getRecordTypeId(),
            Type__c        = type,
            SubType__c     = subType,
            Content__c     = name,
            Country__c     = COUNTRY,
            Language__c    = language,
            Media__c       = MEDIA
        );
    }
}