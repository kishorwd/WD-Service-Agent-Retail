/**
 * Tests for the WD Retail voice concierge: verification, profile choice, orders, eligibility, cases, updates,
 * feedback, knowledge, portal events, transcript, photos, REST endpoints and the action wrappers.
 */
@IsTest
private class WDR_VoiceServiceTest {
    private static final String SESSION = 'test-session-1';
    private static final String MOBILE = '9812345678';
    private static final String FAMILY_MOBILE = '9123456780';

    @TestSetup
    static void setup() {
        Account household = new Account(Name = 'Voice Test Household');
        insert household;
        insert new List<Contact>{
            new Contact(FirstName = 'Asha', LastName = 'Rao', AccountId = household.Id, MobilePhone = '+91 98123 45678', Email = 'asha.rao@example.com'),
            new Contact(FirstName = 'Ravi', LastName = 'Kumar', AccountId = household.Id, MobilePhone = '91234 56780'),
            new Contact(FirstName = 'Meena', LastName = 'Kumar', AccountId = household.Id, MobilePhone = '9123456780')
        };
        Product2 shoe = new Product2(Name = 'Decathlon Trail Running Shoe', IsActive = true);
        insert shoe;
        PricebookEntry price = new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = shoe.Id, UnitPrice = 2499, IsActive = true);
        insert price;
        Contact asha = [SELECT Id FROM Contact WHERE FirstName = 'Asha' LIMIT 1];
        Order o = new Order(AccountId = household.Id, EffectiveDate = Date.today().addDays(-3), Status = 'Draft',
            Pricebook2Id = Test.getStandardPricebookId(), BillToContactId = asha.Id);
        insert o;
        insert new OrderItem(OrderId = o.Id, PricebookEntryId = price.Id, Quantity = 1, UnitPrice = 2499);
        Case existing = new Case(RecordTypeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('FMCG_Case').getRecordTypeId(), ContactId = asha.Id, AccountId = household.Id, Subject = 'Where is my order?', Status = 'Waiting on Customer',
            Origin = 'Voice', Order__c = o.Id, Case_Category__c = 'Order & Delivery', Sub_Category__c = 'Order Not Delivered');
        insert existing;
        insert new EmailMessage(ParentId = existing.Id, Incoming = false, Subject = 'Re: Where is my order?',
            TextBody = 'Please share a photo of the parcel label so that we can trace the shipment with the courier.\nOn Monday someone wrote:\n> old text',
            MessageDate = System.now().addDays(-1), Status = '3');
        insert new WDR_Voice_Article__c(Name = 'Standard 30-Day Return Policy', WDR_Title__c = 'Standard 30-Day Return Policy',
            WDR_Article_Id__c = 'kA0000000000001', WDR_Article_Number__c = '000001466',
            WDR_Summary__c = 'Regular-priced items can be returned within 30 days.', WDR_Body__c = 'Returns are accepted within 30 days of delivery at Decathlon stores.');
    }

    private static String otpFor(Id verificationId) {
        return [SELECT WDR_OTP__c FROM WDR_Voice_Verification__c WHERE Id = :verificationId].WDR_OTP__c;
    }

    private static WDR_VoiceService.VerifyResult verified(String mobile) {
        WDR_VoiceService.OtpResult sent = WDR_VoiceService.sendOtp(mobile, SESSION);
        System.assert(sent.sent, sent.message);
        return WDR_VoiceService.verifyOtp(sent.verificationId, otpFor(sent.verificationId), SESSION);
    }

    private static Id verificationId() {
        return [SELECT Id FROM WDR_Voice_Verification__c WHERE WDR_Verified__c = true ORDER BY CreatedDate DESC LIMIT 1].Id;
    }

    @IsTest
    static void verificationRules() {
        Test.startTest();
        WDR_VoiceService.OtpResult bad = WDR_VoiceService.sendOtp('12345', SESSION);
        WDR_VoiceService.OtpResult unknown = WDR_VoiceService.sendOtp('9000000001', SESSION);
        WDR_VoiceService.OtpResult sent = WDR_VoiceService.sendOtp('98123 45678', SESSION);
        WDR_VoiceService.VerifyResult wrong = WDR_VoiceService.verifyOtp(sent.verificationId, '000000', SESSION);
        WDR_VoiceService.VerifyResult noOtp = WDR_VoiceService.verifyOtp(null, '123456', SESSION);
        WDR_VoiceService.VerifyResult right = WDR_VoiceService.verifyOtp(sent.verificationId, otpFor(sent.verificationId), SESSION);
        WDR_VoiceService.VerifyResult again = WDR_VoiceService.verifyOtp(sent.verificationId, '999999', SESSION);
        Test.stopTest();
        System.assert(!bad.sent);
        System.assert(!unknown.sent);
        System.assert(sent.sent);
        System.assertEquals('ending 5678', sent.maskedMobile);
        System.assert(!wrong.verified);
        System.assertEquals(2, wrong.attemptsLeft);
        System.assert(!noOtp.verified);
        System.assert(right.verified);
        System.assertEquals('Asha Rao', right.customerName);
        System.assert(again.verified, 'an already verified caller stays verified');
        List<WDR_VoiceService.PortalEvent> events = WDR_VoiceService.takeEvents(SESSION);
        Boolean sawSms = false;
        for (WDR_VoiceService.PortalEvent event : events) {
            sawSms = sawSms || event.type == 'sms';
        }
        System.assert(sawSms, 'the demo OTP is shown on the portal');
        System.assertEquals(0, WDR_VoiceService.takeEvents(SESSION).size(), 'cards are shown once');
    }

    @IsTest
    static void lockAfterThreeWrongOtps() {
        WDR_VoiceService.OtpResult sent = WDR_VoiceService.sendOtp(MOBILE, SESSION);
        WDR_VoiceService.verifyOtp(sent.verificationId, '000001', SESSION);
        WDR_VoiceService.verifyOtp(sent.verificationId, '000002', SESSION);
        WDR_VoiceService.VerifyResult third = WDR_VoiceService.verifyOtp(sent.verificationId, '000003', SESSION);
        WDR_VoiceService.VerifyResult after = WDR_VoiceService.verifyOtp(sent.verificationId, otpFor(sent.verificationId), SESSION);
        System.assert(third.locked);
        System.assert(after.locked);
        System.assert(!after.verified);
    }

    @IsTest
    static void familyMobileNeedsAProfileChoice() {
        WDR_VoiceService.VerifyResult result = verified(FAMILY_MOBILE);
        System.assertEquals(2, result.profileCount);
        System.assertEquals(null, result.customerId);
        WDR_VoiceService.SelectResult vague = WDR_VoiceService.selectProfile(verificationId(), 'kumar', SESSION);
        WDR_VoiceService.SelectResult meena = WDR_VoiceService.selectProfile(verificationId(), 'Meena please', SESSION);
        System.assert(!vague.selected, 'a shared surname matches both');
        System.assert(meena.selected);
        System.assertEquals('Meena Kumar', meena.customerName);
    }

    @IsTest
    static void dataNeedsVerification() {
        Boolean blocked = false;
        try {
            WDR_VoiceService.profileSummary(null, null, SESSION);
        } catch (WDR_VoiceService.VoiceException expected) {
            blocked = true;
        }
        System.assert(blocked);
    }

    @IsTest
    static void profileOrdersAndOptions() {
        WDR_VoiceService.VerifyResult who = verified(MOBILE);
        Id vid = verificationId();
        Order o = [SELECT OrderNumber FROM Order LIMIT 1];
        Test.startTest();
        String profile = WDR_VoiceService.profileSummary(vid, who.customerId, SESSION);
        WDR_VoiceService.OrdersResult listed = WDR_VoiceService.orders(vid, who.customerId, null, SESSION);
        WDR_VoiceService.OrdersResult one = WDR_VoiceService.orders(vid, who.customerId, o.OrderNumber, SESSION);
        WDR_VoiceService.OrdersResult missing = WDR_VoiceService.orders(vid, who.customerId, '99999999', SESSION);
        WDR_VoiceService.OptionsResult cancel = WDR_VoiceService.orderOptions(vid, who.customerId, o.OrderNumber, 'cancel', SESSION);
        WDR_VoiceService.OptionsResult ret = WDR_VoiceService.orderOptions(vid, who.customerId, o.OrderNumber, 'return', SESSION);
        WDR_VoiceService.OptionsResult noOrder = WDR_VoiceService.orderOptions(vid, who.customerId, null, 'exchange', SESSION);
        Test.stopTest();
        System.assert(profile.contains('Asha Rao'), profile);
        System.assert(profile.contains('1 open'), profile);
        System.assertEquals(1, listed.orderCount);
        System.assert(one.summary.contains('WD Retail Trail Running Shoe'), 'other brand names are replaced: ' + one.summary);
        System.assert(one.summary.contains('₹2,499'), one.summary);
        System.assertEquals(0, missing.orderCount);
        System.assert(cancel.eligible, 'a draft order can be cancelled');
        System.assert(!ret.eligible, 'an undelivered order cannot be returned');
        System.assert(!noOrder.eligible);
    }

    @IsTest
    static void casesUpdatesAndFeedback() {
        WDR_VoiceService.VerifyResult who = verified(MOBILE);
        Id vid = verificationId();
        Case existing = [SELECT CaseNumber FROM Case WHERE Subject = 'Where is my order?' LIMIT 1];
        Order o = [SELECT OrderNumber FROM Order LIMIT 1];
        Test.startTest();
        WDR_VoiceService.CasesResult listed = WDR_VoiceService.cases(vid, who.customerId, null, SESSION);
        WDR_VoiceService.CasesResult one = WDR_VoiceService.cases(vid, who.customerId, existing.CaseNumber, SESSION);
        WDR_VoiceService.CaseResult dup = WDR_VoiceService.createCase(vid, who.customerId, 'order_not_delivered', 'Order not delivered',
            'My shoes never came', o.OrderNumber, null, 'frustrated', false, SESSION);
        WDR_VoiceService.CaseResult created = WDR_VoiceService.createCase(vid, who.customerId, 'damaged_or_defective', 'Shoe sole came off',
            'The sole came off on the first run', o.OrderNumber, 'zz-999', 'Negative', false, SESSION);
        WDR_VoiceService.CaseResult unknown = WDR_VoiceService.createCase(vid, who.customerId, 'teleport', 'x', 'y', null, null, null, false, SESSION);
        WDR_VoiceService.UpdateResult info = WDR_VoiceService.updateCase(vid, who.customerId, existing.CaseNumber, 'add_info', 'Label photo sent by email', SESSION);
        WDR_VoiceService.UpdateResult escalate = WDR_VoiceService.updateCase(vid, who.customerId, created.caseNumber, 'escalate', 'Too slow', SESSION);
        WDR_VoiceService.UpdateResult callback = WDR_VoiceService.updateCase(vid, who.customerId, created.caseNumber, 'callback', 'After 6 pm', SESSION);
        WDR_VoiceService.UpdateResult close = WDR_VoiceService.updateCase(vid, who.customerId, existing.CaseNumber, 'close', 'Got it, thanks', SESSION);
        WDR_VoiceService.UpdateResult closedAlready = WDR_VoiceService.updateCase(vid, who.customerId, existing.CaseNumber, 'escalate', null, SESSION);
        WDR_VoiceService.UpdateResult bad = WDR_VoiceService.updateCase(vid, who.customerId, created.caseNumber, 'teleport', null, SESSION);
        String feedback = WDR_VoiceService.submitFeedback(vid, who.customerId, 5, 'Very quick', null, SESSION);
        String badRating = WDR_VoiceService.submitFeedback(vid, who.customerId, 9, null, null, SESSION);
        Test.stopTest();
        System.assertEquals(1, listed.caseCount);
        System.assert(one.summary.contains('photo of the parcel label'), 'the latest reply to the customer is read: ' + one.summary);
        System.assert(!one.summary.contains('old text'), 'quoted history is cut');
        System.assert(dup.duplicate, 'an open request on the same order and category is not duplicated');
        System.assert(created.created, created.message);
        Case saved = [SELECT Origin, Case_Category__c, Sub_Category__c, Sentiment__c, Order__c, Priority, Status FROM Case WHERE CaseNumber = :created.caseNumber];
        System.assertEquals('Voice', saved.Origin);
        System.assertEquals('Product Issue', saved.Case_Category__c);
        System.assertEquals('Quality Issue', saved.Sub_Category__c);
        System.assertEquals('Negative', saved.Sentiment__c);
        System.assertEquals('Escalated', saved.Status);
        System.assert(!unknown.created);
        System.assert(info.done);
        System.assert(escalate.done);
        System.assert(callback.done);
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhatId = :saved.Id]);
        System.assert(close.done);
        System.assert(!closedAlready.done);
        System.assert(!bad.done);
        System.assert(feedback.contains('Saved'), feedback);
        System.assert(badRating.contains('1 to 5'));
    }

    @IsTest
    static void safetyCaseAndBatch() {
        insert new Product_Batch__c(Batch_Code__c = 'HS24B119');
        WDR_VoiceService.VerifyResult who = verified(MOBILE);
        WDR_VoiceService.CaseResult created = WDR_VoiceService.createCase(verificationId(), who.customerId, 'product_safety',
            'Glass piece found in food pack', 'I found a piece of glass', null, 'hs24-b119', 'Urgent', false, SESSION);
        System.assert(created.created, created.message);
        Case saved = [SELECT Priority, Severity__c, Product_Batch__c, Case_Type__c FROM Case WHERE CaseNumber = :created.caseNumber];
        System.assertEquals('Critical', saved.Priority);
        System.assertEquals('Critical', saved.Severity__c);
        System.assertEquals('Escalation', saved.Case_Type__c);
        System.assertNotEquals(null, saved.Product_Batch__c);
    }

    @IsTest
    static void knowledgeAnswers() {
        String answer = WDR_VoiceService.helpAnswer('what is the return policy for shoes', SESSION);
        String nothing = WDR_VoiceService.helpAnswer('the', SESSION);
        System.assert(answer.contains('30-Day'), answer);
        System.assert(answer.contains('WD Retail stores'), answer);
        System.assertEquals('', nothing);
        System.assert(WDR_VoiceService.keywordsOf('returns shoes').contains('return'));
        Integer copied = WDR_VoiceArticleSync.sync();
        System.assert(copied >= 0);
        System.assertEquals('A. B.', WDR_VoiceArticleSync.plain('<p>A</p><p>B</p>'));
    }

    @IsTest
    static void transcriptPhotoAndRest() {
        WDR_VoiceService.VerifyResult who = verified(MOBILE);
        WDR_VoiceService.CaseResult created = WDR_VoiceService.createCase(verificationId(), who.customerId, 'wrong_item', 'Wrong size',
            'I got size 9 instead of 8', null, null, null, false, SESSION);
        RestContext.response = new RestResponse();
        RestContext.request = new RestRequest();
        RestContext.request.requestURI = '/services/apexrest/wdr-voice/v1/photo';
        RestContext.request.requestBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
            'sessionKey' => SESSION, 'caseNumber' => created.caseNumber, 'fileName' => 'sole.jpg', 'base64' => EncodingUtil.base64Encode(Blob.valueOf('jpeg'))
        }));
        WDR_VoiceGatewayRest.post();
        System.assert(RestContext.response.responseBody.toString().contains(created.caseNumber), RestContext.response.responseBody.toString());

        RestContext.response = new RestResponse();
        RestContext.request.requestURI = '/services/apexrest/wdr-voice/v1/transcript';
        RestContext.request.requestBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{ 'sessionKey' => SESSION, 'transcript' => 'Caller: hi\nAanya: hello' }));
        WDR_VoiceGatewayRest.post();
        System.assert(RestContext.response.responseBody.toString().contains(created.caseNumber));

        RestContext.response = new RestResponse();
        RestContext.request.requestURI = '/services/apexrest/wdr-voice/v1/events';
        RestContext.request.requestBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{ 'sessionKey' => SESSION }));
        WDR_VoiceGatewayRest.post();
        System.assert(RestContext.response.responseBody.toString().contains('case_created'));

        RestContext.response = new RestResponse();
        RestContext.request.requestURI = '/services/apexrest/wdr-voice/v1/photo';
        RestContext.request.requestBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{ 'sessionKey' => 'other-session', 'base64' => 'eA==' }));
        WDR_VoiceGatewayRest.post();
        System.assertEquals(400, RestContext.response.statusCode, 'photos need a verified session');

        RestContext.response = new RestResponse();
        RestContext.request.requestURI = '/services/apexrest/wdr-voice/v1/nope';
        WDR_VoiceGatewayRest.post();
        System.assertEquals(404, RestContext.response.statusCode);
        System.assertEquals(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :[SELECT Id FROM Case WHERE CaseNumber = :created.caseNumber].Id]);
    }

    @IsTest
    static void actionWrappers() {
        WDR_Voice_SendOtp.Request send = new WDR_Voice_SendOtp.Request();
        send.mobileNumber = MOBILE;
        send.sessionKey = SESSION;
        WDR_Voice_SendOtp.Response sent = WDR_Voice_SendOtp.run(new List<WDR_Voice_SendOtp.Request>{ send })[0];
        WDR_Voice_VerifyOtp.Request check = new WDR_Voice_VerifyOtp.Request();
        check.verificationId = sent.verificationId;
        check.otp = otpFor(sent.verificationId);
        check.sessionKey = SESSION;
        WDR_Voice_VerifyOtp.Response ok = WDR_Voice_VerifyOtp.run(new List<WDR_Voice_VerifyOtp.Request>{ check })[0];
        System.assert(ok.verified);
        String vid = sent.verificationId;
        String cid = ok.customerId;
        Order o = [SELECT OrderNumber FROM Order LIMIT 1];
        Case existing = [SELECT CaseNumber FROM Case WHERE Subject = 'Where is my order?' LIMIT 1];

        WDR_Voice_SelectProfile.Request pick = new WDR_Voice_SelectProfile.Request();
        pick.verificationId = vid;
        pick.nameHint = 'Asha';
        System.assert(WDR_Voice_SelectProfile.run(new List<WDR_Voice_SelectProfile.Request>{ pick })[0].selected);

        WDR_Voice_GetProfile.Request profile = new WDR_Voice_GetProfile.Request();
        profile.verificationId = vid;
        profile.customerId = cid;
        System.assertNotEquals(null, WDR_Voice_GetProfile.run(new List<WDR_Voice_GetProfile.Request>{ profile })[0].summary);

        WDR_Voice_GetOrders.Request orders = new WDR_Voice_GetOrders.Request();
        orders.verificationId = vid;
        orders.customerId = cid;
        System.assertEquals(1, WDR_Voice_GetOrders.run(new List<WDR_Voice_GetOrders.Request>{ orders })[0].orderCount);

        WDR_Voice_CheckOrderOptions.Request options = new WDR_Voice_CheckOrderOptions.Request();
        options.verificationId = vid;
        options.customerId = cid;
        options.orderNumber = o.OrderNumber;
        options.intent = 'cancel';
        System.assert(WDR_Voice_CheckOrderOptions.run(new List<WDR_Voice_CheckOrderOptions.Request>{ options })[0].eligible);

        WDR_Voice_GetCases.Request cases = new WDR_Voice_GetCases.Request();
        cases.verificationId = vid;
        cases.customerId = cid;
        System.assertEquals(1, WDR_Voice_GetCases.run(new List<WDR_Voice_GetCases.Request>{ cases })[0].caseCount);

        WDR_Voice_CreateCase.Request create = new WDR_Voice_CreateCase.Request();
        create.verificationId = vid;
        create.customerId = cid;
        create.category = 'refund_status';
        create.issueSummary = 'Refund status';
        create.customerWords = 'Where is my refund?';
        WDR_Voice_CreateCase.Response made = WDR_Voice_CreateCase.run(new List<WDR_Voice_CreateCase.Request>{ create })[0];
        System.assert(made.created, made.message);

        WDR_Voice_UpdateCase.Request change = new WDR_Voice_UpdateCase.Request();
        change.verificationId = vid;
        change.customerId = cid;
        change.caseNumber = existing.CaseNumber;
        change.action = 'add_info';
        change.customerWords = 'Sent the label photo';
        System.assert(WDR_Voice_UpdateCase.run(new List<WDR_Voice_UpdateCase.Request>{ change })[0].done);

        WDR_Voice_SubmitFeedback.Request rate = new WDR_Voice_SubmitFeedback.Request();
        rate.verificationId = vid;
        rate.customerId = cid;
        rate.rating = 4;
        rate.caseNumber = made.caseNumber;
        System.assert(WDR_Voice_SubmitFeedback.run(new List<WDR_Voice_SubmitFeedback.Request>{ rate })[0].message.contains('Saved'));

        WDR_Voice_SearchHelp.Request help = new WDR_Voice_SearchHelp.Request();
        help.question = 'return policy';
        System.assert(WDR_Voice_SearchHelp.run(new List<WDR_Voice_SearchHelp.Request>{ help })[0].found);

        // not verified: the wrappers return the safe message instead of failing
        WDR_Voice_GetCases.Request stranger = new WDR_Voice_GetCases.Request();
        stranger.verificationId = 'not-an-id';
        stranger.customerId = cid;
        System.assert(WDR_Voice_GetCases.run(new List<WDR_Voice_GetCases.Request>{ stranger })[0].message.contains('not verified'));
    }

    @IsTest
    static void formatting() {
        System.assertEquals('₹1,25,000', WDR_VoiceService.rupees(125000));
        System.assertEquals('₹999', WDR_VoiceService.rupees(999));
        System.assertEquals('amount not recorded', WDR_VoiceService.rupees(null));
        System.assertEquals('registered, waiting to be picked up by the team', WDR_VoiceService.statusWords('New', false));
        System.assertEquals('waiting for information from you', WDR_VoiceService.statusWords('Waiting on Customer', false));
        System.assertEquals('closed', WDR_VoiceService.statusWords('Working', true));
        System.assertEquals('delivered', WDR_VoiceService.orderStatusWords('Delivered'));
        System.assertEquals('being processed', WDR_VoiceService.orderStatusWords('Draft'));
        System.assertEquals('Hello there, this reply is long enough to be kept', WDR_VoiceService.latestReply('Hello there, this reply is long enough to be kept\nOn Mon wrote: x'));
        System.assert(WDR_VoiceService.categoryKeys().contains('product_safety'));
    }
}
