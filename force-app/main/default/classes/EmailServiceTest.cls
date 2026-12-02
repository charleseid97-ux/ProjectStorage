/** ──────────────────────────────────────
 * @description Test class for EmailService.
 *              Covers recipient type resolution (submitter, current/next approvers,
 *              record owner, queue expansion), additional recipient resolution,
 *              and sendTemplateEmail early-return guards.
 *              Email engine (US-ImproveEmailServiceEngine): build() on a Custom Email Alert, Apex-built requests (no template, queues, users, chunking, template subject override),
 *                  configuration errors, send() removing the invalid addresses Salesforce rejects (WARN logs), the dry run (dry-run addresses, subject prefix, real recipients banner), an email without To recipient
 *                  (sent to the No Recipient Addresses, subject prefix, banner, WARN log), and the Flow action CustomEmailAlertFlowAction.
 *              Custom Email Recipients: in-memory rows cover addresses, conditions, record fields (a user in To being the recipient record), queues, public groups and their configuration errors.
 *              US-20337: an in-memory Apex row (class implementing EmailService.RecipientResolver) and an unknown class.
 *              US-20095: no deployed Custom Metadata is read: the alert is an in-memory record put in EmailService's cache (alertsByName / recipientRulesByAlertName) and its template is created by the test,
 *                  so adding or changing Custom Email Alerts and Recipients in any org never changes what this class runs, its result or its limits.
 * @author Charles EID
 * @covers EmailService   97%   [01-12-26]
 * @covers CustomEmailAlertFlowAction   100%   [01-12-26]
 * @lastModifiedBy Charles EID   [01-12-26]
 ────────────────────────────────────── */
@IsTest
public class EmailServiceTest {

    private static final String QUEUE_NAME = 'EST_Queue';
    private static final String GROUP_NAME = 'EST_Regular_Group';
    private static final String TEMPLATE_NAME = 'EST_Test_Template';
    private static final String ALERT_NAME = 'EST_Test_Alert';
    private static final String DRY_RUN_ADDRESS = 'est.dryrun@example.com';
    private static final String NO_RECIPIENT_ADDRESS = 'est.norecipient@example.com';

    // A queue and a public group whose only member is the running user, the test's own email template (Classic HTML on Case), the dry-run address (tests don't see the org's custom setting data) and the Case the template is rendered with
    @TestSetup
    static void setupTestData() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Group queue = new Group(Name = QUEUE_NAME, DeveloperName = QUEUE_NAME, Type = 'Queue');
            Group publicGroup = new Group(Name = GROUP_NAME, DeveloperName = GROUP_NAME, Type = 'Regular');
            insert new List<Group>{ queue, publicGroup };
            insert new List<GroupMember>{ new GroupMember(GroupId = queue.Id, UserOrGroupId = UserInfo.getUserId()), new GroupMember(GroupId = publicGroup.Id, UserOrGroupId = UserInfo.getUserId()) };
            insert new EmailTemplate(Name = 'EST Test Template', DeveloperName = TEMPLATE_NAME, TemplateType = 'custom', FolderId = UserInfo.getUserId(), IsActive = true,
                                     Subject = 'EST {!Case.Subject}', HtmlValue = '<p>EST {!Case.Subject}</p>', Body = 'EST {!Case.Subject}');
        }
        insert new EmailServiceSettings__c(SetupOwnerId = UserInfo.getOrganizationId(), DryRunAddresses__c = DRY_RUN_ADDRESS, NoRecipientAddresses__c = NO_RECIPIENT_ADDRESS);
        insert new Case(Subject = 'EST AI Agent request', AgentName__c = 'EST Requested Agent');
    }

    @IsTest
    static void testSendTemplateEmail() {
        Id currentUserId = UserInfo.getUserId();
        Case testCase = [SELECT Id FROM Case LIMIT 1];

        Test.startTest();

        // Early returns: no recipient, or a template that doesn't exist
        EmailService.sendTemplateEmail('SomeTemplate', null, null);
        EmailService.sendTemplateEmail('SomeTemplate', null, new Set<Id>());
        EmailService.sendTemplateEmail('NonExistent_Template_XYZ', currentUserId, new Set<Id>{ currentUserId });
        EmailService.sendTemplateEmail('SomeTemplate', null, null, null);
        EmailService.sendTemplateEmail('NonExistent_Template_XYZ', null, new Set<Id>(), new List<String>{ 'someone@example.com' });
        Integer invocationsAfterGuards = Limits.getEmailInvocations();
        // The test template: raw addresses only (a blank line is skipped, not sent as an empty "to" address), then a user and a raw address
        EmailService.sendTemplateEmail(TEMPLATE_NAME, testCase.Id, new Set<Id>(), new List<String>{ 'ops-alert@example.com', ' ', 'second-alert@example.com' });
        EmailService.sendTemplateEmail(TEMPLATE_NAME, testCase.Id, new Set<Id>{ currentUserId }, new List<String>{ 'ops-alert@example.com' });
        Integer invocationsAfterSends = Limits.getEmailInvocations();

        Test.stopTest();

        System.assertEquals(0, invocationsAfterGuards, 'No recipient or a missing template: nothing is sent');
        System.assertEquals(2, invocationsAfterSends, 'One sendEmail per call with recipients and an existing template');
    }

    // resolveRecipientIds and resolveAdditionalRecipientIds
    @IsTest
    static void testResolveRecipientIds() {
        User runningUser = [SELECT Id, Username FROM User WHERE Id = :UserInfo.getUserId()];
        Id queueId = [SELECT Id FROM Group WHERE DeveloperName = :QUEUE_NAME].Id;
        Case agentRequest = [SELECT Id, OwnerId FROM Case LIMIT 1];

        Test.startTest();

        Set<Id> emptyTypes = EmailService.resolveRecipientIds(new Set<String>(), null, null, null, null, null);
        Set<Id> nullTypes = EmailService.resolveRecipientIds(null, null, null, null, null, null);
        Set<Id> submitter = EmailService.resolveRecipientIds(new Set<String>{ 'Submitter' }, null, null, runningUser.Id, null, null);
        Set<Id> currentApprovers = EmailService.resolveRecipientIds(new Set<String>{ 'CurrentStepApprovers' }, new Set<Id>{ queueId }, null, null, null, null);
        Set<Id> nextApprovers = EmailService.resolveRecipientIds(new Set<String>{ 'NextStepApprovers' }, null, new Set<Id>{ runningUser.Id }, null, null, null);
        Set<Id> recordOwner = EmailService.resolveRecipientIds(new Set<String>{ 'RecordOwner' }, null, null, null, agentRequest.Id, 'Case');
        Set<Id> blankAdditional = EmailService.resolveAdditionalRecipientIds(null, null);
        Set<Id> additionalUser = EmailService.resolveAdditionalRecipientIds(null, runningUser.Username);
        Set<Id> additionalQueue = EmailService.resolveAdditionalRecipientIds(QUEUE_NAME, null);

        Test.stopTest();

        System.assertEquals(0, emptyTypes.size(), 'Should return empty set for empty types');
        System.assertEquals(0, nullTypes.size(), 'Should return empty set for null types');
        System.assert(submitter.contains(runningUser.Id), 'Should include the submitter');
        System.assert(currentApprovers.contains(runningUser.Id), 'Should expand queue approver to its user member');
        System.assert(nextApprovers.contains(runningUser.Id), 'Should include the next step approver');
        System.assert(recordOwner.contains(agentRequest.OwnerId), 'Should resolve the record owner');
        System.assertEquals(0, blankAdditional.size(), 'Should return empty set for blank inputs');
        System.assert(additionalUser.contains(runningUser.Id), 'Should resolve user by username');
        System.assert(additionalQueue.contains(runningUser.Id), 'Should resolve queue members as recipients');
    }

    // Engine: a Custom Email Alert (in memory), Apex-built requests, in-memory recipient rows and the configuration errors
    @IsTest
    static void testBuild() {
        String userEmail = UserInfo.getUserEmail().toLowerCase();
        Id queueId = [SELECT Id FROM Group WHERE DeveloperName = :QUEUE_NAME].Id;
        Case agentRequest = [SELECT Id FROM Case LIMIT 1];
        // The alert with its Address rows (one per list, one whose condition is false) and the running user as recipient; its own subject tells its messages apart
        useTestAlert(new List<CustomEmailRecipient__mdt>{ newRule('To', 'Address', 'est.alert.to@example.com', null), newRule('Cc', 'Address', 'est.alert.cc@example.com', null),
                                                          newRule('Bcc', 'Address', 'est.alert.bcc@example.com', null), newRule('To', 'Address', 'est.alert.skipped@example.com', 'ISBLANK(Subject)') });
        EmailService.EmailRequest alertRequest = new EmailService.EmailRequest(ALERT_NAME, agentRequest.Id);
        alertRequest.dryRun = false;
        alertRequest.recipientId = UserInfo.getUserId();
        alertRequest.subject = ALERT_NAME;

        EmailService.EmailRequest bulkRequest = newApexRequest();
        bulkRequest.subject = 'EST subject {X}';
        bulkRequest.htmlBody = '<p>EST body {X}</p>';
        bulkRequest.replacements.put('{X}', 'Replaced');
        for (Integer i = 0; i < 130; i++) bulkRequest.to.addresses.add('est.to' + i + '@example.com');
        for (Integer i = 0; i < 40; i++) bulkRequest.cc.addresses.add('est.cc' + i + '@example.com');
        bulkRequest.to.queues.add(QUEUE_NAME);
        bulkRequest.bcc.userOrGroupIds.add(queueId);
        EmailService.EmailRequest templateRequest = new EmailService.EmailRequest();
        templateRequest.templateDeveloperName = TEMPLATE_NAME;
        templateRequest.whatId = agentRequest.Id;
        templateRequest.recipientId = UserInfo.getUserId();
        templateRequest.subject = 'EST override {X}';
        templateRequest.replacements.put('{X}', 'Replaced');
        templateRequest.sender = EmailService.Sender.ORG_WIDE;
        templateRequest.orgWideAddress = Label.EmailService_DefaultOrgWideAddress;
        EmailService.EmailRequest inactiveRequest = new EmailService.EmailRequest();
        inactiveRequest.isActive = false;
        EmailService.EmailRequest dryRunRequest = newApexRequest();
        dryRunRequest.dryRun = true;
        dryRunRequest.recipientId = UserInfo.getUserId();
        dryRunRequest.cc.addresses.add('est.dryrun.cc@example.com');
        EmailService.EmailRequest noToRecipient = newApexRequest();
        noToRecipient.to.addresses.clear();
        noToRecipient.cc.addresses.add('est.norecipient.cc@example.com');
        noToRecipient.whatId = agentRequest.Id;
        // In-memory Custom Email Recipients on the test Case (created by the running user, its subject filled)
        EmailService.EmailRequest ruleRequest = newApexRequest();
        ruleRequest.to.addresses.clear();
        ruleRequest.whatId = agentRequest.Id;
        ruleRequest.recipientRules.addAll(new List<CustomEmailRecipient__mdt>{ newRule('To', 'Address', 'est.rule.a@example.com', null), newRule('To', 'Address', 'est.rule.b@example.com', null), newRule('To', 'RecordField', 'CreatedById', null), newRule('Cc', 'RecordField', 'CreatedBy.Email', null), newRule('Cc', 'Address', 'est.rule.true@example.com', 'NOT(ISBLANK(Subject))'), newRule('Cc', 'Address', 'est.rule.false@example.com', 'ISBLANK(Subject)'), newRule('Cc', 'PublicGroup', GROUP_NAME, null), newRule('Bcc', 'RecordField', 'CreatedById', null), newRule('Bcc', 'Queue', QUEUE_NAME, null) });
        // US-20337: an Apex row, its users added as addresses (never as the recipient record)
        EmailService.EmailRequest resolverRequest = newRuleRequest(agentRequest.Id, newRule('Cc', 'Apex', 'EmailServiceTest.RunningUserResolver', null));

        EmailService.EmailRequest unknownTemplate = newApexRequest();
        unknownTemplate.templateDeveloperName = 'EST_Unknown_Template';
        EmailService.EmailRequest unknownQueue = newApexRequest();
        unknownQueue.to.queues.add('EST_Unknown_Queue');
        EmailService.EmailRequest noBody = newApexRequest();
        noBody.htmlBody = null;
        EmailService.EmailRequest groupRecipient = newApexRequest();
        groupRecipient.recipientId = queueId;
        EmailService.EmailRequest orgWideWithoutAddress = newApexRequest();
        orgWideWithoutAddress.sender = EmailService.Sender.ORG_WIDE;
        EmailService.EmailRequest unknownOrgWide = newApexRequest();
        unknownOrgWide.sender = EmailService.Sender.ORG_WIDE;
        unknownOrgWide.orgWideAddress = 'est.unknown.sender@example.com';
        Map<String, EmailService.EmailRequest> requestsByExpectedError = new Map<String, EmailService.EmailRequest>{ 'Email template(s) not found' => unknownTemplate, 'Queue(s) not found' => unknownQueue, 'needs a subject and an HTML body' => noBody, 'must be a Contact, Lead or User' => groupRecipient, 'has no orgWideAddress' => orgWideWithoutAddress, 'Org-wide email address(es) not found' => unknownOrgWide, 'is not a valid formula' => newRuleRequest(agentRequest.Id, newRule('Cc', 'Address', 'est.rule@example.com', 'NoSuchField__c = 1')), 'there is no Record Id' => newRuleRequest(null, newRule('Cc', 'RecordField', 'OwnerId', null)), 'not a User, Queue or Group' => newRuleRequest(agentRequest.Id, newRule('Cc', 'RecordField', 'Id', null)), 'Public group(s) not found' => newRuleRequest(null, newRule('Cc', 'PublicGroup', 'EST_Unknown_Group', null)), 'is not an Apex class implementing' => newRuleRequest(agentRequest.Id, newRule('Cc', 'Apex', 'EST_No_Such_Class', null)) };

        Test.startTest();

        Map<String, Set<String>> alertAddresses = getAddressesBySubject(EmailService.build(new List<EmailService.EmailRequest>{ alertRequest })).get(ALERT_NAME);
        List<Messaging.SingleEmailMessage> apexEmails = EmailService.build(new List<EmailService.EmailRequest>{ bulkRequest, templateRequest, inactiveRequest });
        List<Messaging.SingleEmailMessage> dryRunEmails = EmailService.build(new List<EmailService.EmailRequest>{ dryRunRequest });
        List<Messaging.SingleEmailMessage> noRecipientEmails = EmailService.build(new List<EmailService.EmailRequest>{ noToRecipient });
        List<Messaging.SingleEmailMessage> ruleEmails = EmailService.build(new List<EmailService.EmailRequest>{ ruleRequest });
        List<Messaging.SingleEmailMessage> ruleEmailsRebuilt = EmailService.build(new List<EmailService.EmailRequest>{ ruleRequest });
        List<Messaging.SingleEmailMessage> resolverEmails = EmailService.build(new List<EmailService.EmailRequest>{ resolverRequest });
        Map<String, String> errorsByExpectedError = new Map<String, String>();
        for (String expectedError : requestsByExpectedError.keySet()) errorsByExpectedError.put(expectedError, getBuildError(requestsByExpectedError.get(expectedError)));
        String unknownAlertError;
        try {
            EmailService.EmailRequest unknownAlert = new EmailService.EmailRequest('EST_Unknown_Alert', null);
        }
        catch (EmailService.EmailServiceException e) {
            unknownAlertError = e.getMessage();
        }

        Test.stopTest();

        System.assertNotEquals(null, alertAddresses, 'The alert is built');
        System.assert(alertAddresses.get('To').contains('est.alert.to@example.com'), 'The alert\'s To row: ' + alertAddresses.get('To'));
        System.assert(alertAddresses.get('Cc').contains('est.alert.cc@example.com'), 'The alert\'s Cc row: ' + alertAddresses.get('Cc'));
        System.assert(alertAddresses.get('Bcc').contains('est.alert.bcc@example.com'), 'The alert\'s Bcc row: ' + alertAddresses.get('Bcc'));
        System.assert(!alertAddresses.get('To').contains('est.alert.skipped@example.com'), 'A row whose condition is false is skipped');
        System.assertEquals(3, apexEmails.size(), '132 To / 40 Cc split into 2 messages, 1 message for the template request, none for the inactive one');
        System.assertEquals(100, apexEmails[0].getToAddresses().size(), 'At most 100 To per message');
        System.assertEquals(25, apexEmails[0].getCcAddresses().size(), 'At most 25 Cc per message');
        System.assertEquals(new List<String>{ userEmail }, apexEmails[0].getBccAddresses(), 'The queue member in Bcc');
        System.assertEquals(32, apexEmails[1].getToAddresses().size(), '131 addresses + the To queue member: the rest in the second message');
        System.assertEquals(15, apexEmails[1].getCcAddresses().size(), 'The remaining Cc in the second message');
        System.assertEquals('EST subject Replaced', apexEmails[0].getSubject(), 'Replacements are applied to the subject');
        System.assertEquals('<p>EST body Replaced</p>', apexEmails[1].getHtmlBody(), 'Every message carries the same body');
        System.assertEquals(null, apexEmails[0].getOrgWideEmailAddressId(), 'Current user sender: no org-wide address');
        System.assertEquals(UserInfo.getUserId(), apexEmails[2].getTargetObjectId(), 'The recipient record receives the email');
        System.assertEquals('EST override Replaced', apexEmails[2].getSubject(), 'The request subject overrides the template subject');
        System.assert(apexEmails[2].getHtmlBody().contains('EST AI Agent request'), 'The template is rendered on the record: ' + apexEmails[2].getHtmlBody());
        System.assertNotEquals(null, apexEmails[2].getOrgWideEmailAddressId(), 'Org-wide sender resolved');

        System.assertEquals(1, dryRunEmails.size(), 'A dry run is a single message');
        System.assertEquals(new List<String>{ DRY_RUN_ADDRESS }, dryRunEmails[0].getToAddresses(), 'A dry run goes to the dry-run addresses only');
        System.assert(dryRunEmails[0].getCcAddresses() == null || dryRunEmails[0].getCcAddresses().isEmpty(), 'A dry run has no Cc');
        System.assertEquals(null, dryRunEmails[0].getTargetObjectId(), 'The recipient record doesn\'t receive a dry run');
        System.assert(dryRunEmails[0].getSubject().startsWith(EmailService.DRY_RUN_SUBJECT_PREFIX), 'The subject is prefixed: ' + dryRunEmails[0].getSubject());
        System.assert(dryRunEmails[0].getHtmlBody().contains('est.dryrun.cc@example.com') && dryRunEmails[0].getHtmlBody().contains(UserInfo.getUserEmail() + '&gt; (recipient record)'), 'The real recipients are listed in the body, the recipient record by its email');

        System.assertEquals(1, noRecipientEmails.size(), 'An email without To recipient is still sent, as a single message');
        System.assertEquals(new List<String>{ NO_RECIPIENT_ADDRESS }, noRecipientEmails[0].getToAddresses(), 'An email without To recipient goes to the No Recipient Addresses only');
        System.assert(noRecipientEmails[0].getCcAddresses() == null || noRecipientEmails[0].getCcAddresses().isEmpty(), 'Its Cc doesn\'t receive it');
        System.assert(noRecipientEmails[0].getSubject().startsWith(EmailService.NO_RECIPIENT_SUBJECT_PREFIX), 'The subject is prefixed: ' + noRecipientEmails[0].getSubject());
        System.assert(noRecipientEmails[0].getHtmlBody().contains('est.norecipient.cc@example.com') && noRecipientEmails[0].getHtmlBody().contains(agentRequest.Id), 'Its Cc and its record are listed in the body');

        System.assertEquals(1, ruleEmails.size(), 'One message for the in-memory rows');
        System.assertEquals(new Set<String>{ 'est.rule.a@example.com', 'est.rule.b@example.com' }, new Set<String>(ruleEmails[0].getToAddresses()), 'To: the address of each Address row, the user of the record field CreatedById being the recipient record');
        System.assertEquals(UserInfo.getUserId(), ruleEmails[0].getTargetObjectId(), 'A record field user in To is the recipient record, like the Flow\'s Recipient Id');
        System.assertEquals(new Set<String>{ 'est.rule.true@example.com', userEmail }, new Set<String>(ruleEmails[0].getCcAddresses()), 'Cc: the record field path CreatedBy.Email, the row whose condition is true and the public group member, not the row whose condition is false');
        System.assertEquals(new List<String>{ userEmail }, ruleEmails[0].getBccAddresses(), 'Bcc: the user of the record field CreatedById (outside To: an address) and the queue member, once');
        System.assertEquals(new Set<String>(ruleEmails[0].getToAddresses()), new Set<String>(ruleEmailsRebuilt[0].getToAddresses()), 'A second build of the same request adds nobody');
        System.assertEquals(UserInfo.getUserId(), ruleEmailsRebuilt[0].getTargetObjectId(), 'A second build keeps the same recipient record');
        System.assertEquals(new List<String>{ userEmail }, resolverEmails[0].getCcAddresses(), 'An Apex row adds the users its class returns for the record');

        for (String expectedError : errorsByExpectedError.keySet()) System.assert(String.valueOf(errorsByExpectedError.get(expectedError)).contains(expectedError), 'Expected "' + expectedError + '", got: ' + errorsByExpectedError.get(expectedError));
        System.assertEquals('Custom Email Alert "EST_Unknown_Alert" not found.', unknownAlertError, 'An unknown alert name throws');
    }

    // Engine: send() removing the invalid addresses (the result depends on the org's deliverability, so it isn't asserted), then the Flow action built on it
    @IsTest
    static void testSend() {
        Case testCase = [SELECT Id FROM Case LIMIT 1];
        useTestAlert(new List<CustomEmailRecipient__mdt>{ newRule('To', 'Address', 'est.alert.to@example.com', null) });
        EmailService.EmailRequest partlyInvalid = newApexRequest();
        partlyInvalid.to.addresses.add('est invalid to');
        partlyInvalid.cc.addresses.add('est invalid cc');
        EmailService.EmailRequest onlyInvalid = newApexRequest();
        onlyInvalid.to.addresses.clear();
        onlyInvalid.to.addresses.add('est invalid only');
        EmailService.EmailRequest noToRecipient = newApexRequest();
        noToRecipient.to.addresses.clear();
        List<CustomEmailAlertFlowAction.Request> flowRequests = new List<CustomEmailAlertFlowAction.Request>{ newFlowRequest(testCase.Id, new List<String>{ '{_Token_}' }, new List<String>{ 'Value' }), newFlowRequest(testCase.Id, null, null) };
        flowRequests[0].additionalToAddresses = 'est.flow.to1@example.com, est.flow.to2@example.com';
        flowRequests[0].additionalCcAddresses = 'est.flow.cc@example.com';
        flowRequests[1].dryRun = true;
        CustomEmailAlertFlowAction.Request mismatchRequest = newFlowRequest(testCase.Id, new List<String>{ '{_A_}', '{_B_}' }, new List<String>{ 'Value' });

        Test.startTest();

        Set<String> splitAddresses = EmailService.splitValues(' a@example.com, b@example.com;c@example.com\n,a@example.com ');
        // The request the Flow action builds, outside dry run (the alert's own Dry Run would send it to the dry-run addresses only)
        List<EmailService.EmailRequest> additionalRequests = CustomEmailAlertFlowAction.buildRequests(new List<CustomEmailAlertFlowAction.Request>{ flowRequests[0] });
        additionalRequests[0].dryRun = false;
        Map<String, Set<String>> additionalAddresses = getAddressesBySubject(EmailService.build(additionalRequests)).values()[0];
        EmailService.send(new List<EmailService.EmailRequest>{ partlyInvalid, onlyInvalid, noToRecipient });
        Integer invocationsBeforeFlow = Limits.getEmailInvocations();
        CustomEmailAlertFlowAction.sendCustomEmailAlerts(flowRequests);
        Integer flowInvocations = Limits.getEmailInvocations() - invocationsBeforeFlow;
        String mismatchError;
        try {
            CustomEmailAlertFlowAction.sendCustomEmailAlerts(new List<CustomEmailAlertFlowAction.Request>{ mismatchRequest });
        }
        catch (EmailService.EmailServiceException e) {
            mismatchError = e.getMessage();
        }

        Test.stopTest();

        System.assertEquals(new Set<String>{ 'a@example.com', 'b@example.com', 'c@example.com' }, splitAddresses, 'Commas, semicolons and line breaks all separate addresses, trimmed and without duplicates');
        System.assert(additionalAddresses.get('To').containsAll(new Set<String>{ 'est.flow.to1@example.com', 'est.flow.to2@example.com', 'est.alert.to@example.com' }), 'The Flow\'s Additional To Addresses join the alert\'s rows in To: ' + additionalAddresses.get('To'));
        System.assert(additionalAddresses.get('Cc').contains('est.flow.cc@example.com'), 'The Flow\'s Additional Cc Addresses are in Cc: ' + additionalAddresses.get('Cc'));
        System.assertEquals(1, flowInvocations, 'Every Flow interview is sent in a single sendEmail');
        System.assert(mismatchError != null && mismatchError.contains('2 Replacement Tokens for 1 Replacement Values'), 'Tokens and values of different sizes make the Flow fail: ' + mismatchError);
    }

    // In-memory Custom Email Alert on the test template, with its rows, put in EmailService's cache: getAlert never reads the deployed records for it
    private static void useTestAlert(List<CustomEmailRecipient__mdt> rules) {
        EmailService.alertsByName.put(ALERT_NAME, new CustomEmailAlert__mdt(DeveloperName = ALERT_NAME, IsActive__c = true, DryRun__c = false, EmailTemplate__c = TEMPLATE_NAME, Sender__c = 'CURRENT_USER', LogFailures__c = true));
        EmailService.recipientRulesByAlertName.put(ALERT_NAME, rules);
    }

    // Apex-built request without template: subject, body, one To address, sent as the running user
    private static EmailService.EmailRequest newApexRequest() {
        EmailService.EmailRequest request = new EmailService.EmailRequest();
        request.subject = 'EST subject';
        request.htmlBody = '<p>EST body</p>';
        request.to.addresses.add('est.to@example.com');
        request.sender = EmailService.Sender.CURRENT_USER;
        return request;
    }

    // In-memory Custom Email Recipient row
    private static CustomEmailRecipient__mdt newRule(String sendAs, String type, String value, String condition) {
        return new CustomEmailRecipient__mdt(DeveloperName = 'EST' + sendAs + type, SendAs__c = sendAs, Type__c = type, Value__c = value, Condition__c = condition);
    }

    // Apex-built request (one To address) with one in-memory row, for the row configuration errors
    private static EmailService.EmailRequest newRuleRequest(Id recordId, CustomEmailRecipient__mdt rule) {
        EmailService.EmailRequest request = newApexRequest();
        request.whatId = recordId;
        request.recipientRules.add(rule);
        return request;
    }

    // Flow action input on the test alert, the running user as recipient
    private static CustomEmailAlertFlowAction.Request newFlowRequest(Id recordId, List<String> replacementTokens, List<String> replacementValues) {
        CustomEmailAlertFlowAction.Request request = new CustomEmailAlertFlowAction.Request();
        request.alertName = ALERT_NAME;
        request.recordId = recordId;
        request.recipientId = UserInfo.getUserId();
        request.replacementTokens = replacementTokens;
        request.replacementValues = replacementValues;
        return request;
    }

    private static String getBuildError(EmailService.EmailRequest request) {
        try {
            EmailService.build(new List<EmailService.EmailRequest>{ request });
        }
        catch (EmailService.EmailServiceException e) {
            return e.getMessage();
        }
        return null;
    }

    // To / Cc / Bcc addresses (lower-case) of the messages of each request, the request being known by its subject
    private static Map<String, Map<String, Set<String>>> getAddressesBySubject(List<Messaging.SingleEmailMessage> emails) {
        Map<String, Map<String, Set<String>>> addressesBySubject = new Map<String, Map<String, Set<String>>>();
        for (Messaging.SingleEmailMessage email : emails) {
            if (!addressesBySubject.containsKey(email.getSubject())) addressesBySubject.put(email.getSubject(), new Map<String, Set<String>>{ 'To' => new Set<String>(), 'Cc' => new Set<String>(), 'Bcc' => new Set<String>() });
            Map<String, Set<String>> addressesBySendAs = addressesBySubject.get(email.getSubject());
            if (email.getToAddresses() != null) addressesBySendAs.get('To').addAll(email.getToAddresses());
            if (email.getCcAddresses() != null) addressesBySendAs.get('Cc').addAll(email.getCcAddresses());
            if (email.getBccAddresses() != null) addressesBySendAs.get('Bcc').addAll(email.getBccAddresses());
        }
        return addressesBySubject;
    }

    // Apex row of testBuild: the running user for every record
    public class RunningUserResolver implements EmailService.RecipientResolver {
        public Map<Id, Set<Id>> getUserIds(Set<Id> recordIds) {
            Map<Id, Set<Id>> userIdsByRecordId = new Map<Id, Set<Id>>();
            for (Id recordId : recordIds) userIdsByRecordId.put(recordId, new Set<Id>{ UserInfo.getUserId() });
            return userIdsByRecordId;
        }
    }
}
