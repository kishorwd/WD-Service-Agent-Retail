/**
 * Tests for the phone agent: number matching, name check, cases from known and unknown callers, queueing, dialling,
 * answers, retries, hand-over to a person, REST endpoints, action wrappers and the case button.
 */
@IsTest
private class WDR_PhoneServiceTest {
    private static final String SESSION = 'phone-test-1';
    private static final String MOBILE = '9812345678';
    private static final String FAMILY_MOBILE = '9123456780';

    @TestSetup
    static void setup() {
        Account household = new Account(Name = 'Phone Test Household');
        insert household;
        insert new List<Contact>{
            new Contact(FirstName = 'Asha', LastName = 'Rao', AccountId = household.Id, MobilePhone = '+91 98123 45678'),
            new Contact(FirstName = 'Ravi', LastName = 'Kumar', AccountId = household.Id, MobilePhone = '91234 56780'),
            new Contact(FirstName = 'Meena', LastName = 'Kumar', AccountId = household.Id, MobilePhone = '9123456780'),
            new Contact(FirstName = 'Nophone', LastName = 'Person', AccountId = household.Id)
        };
        Contact asha = contactNamed('Asha');
        insert new Order(AccountId = household.Id, EffectiveDate = Date.today().addDays(-3), Status = 'Draft',
            Pricebook2Id = Test.getStandardPricebookId(), BillToContactId = asha.Id);
        insert newCase(asha, 'Order & Delivery', 'Order Not Delivered');
    }

    private static Contact contactNamed(String firstName) {
        return [SELECT Id, AccountId FROM Contact WHERE FirstName = :firstName LIMIT 1];
    }

    private static Case newCase(Contact customer, String category, String subCategory) {
        return new Case(RecordTypeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('FMCG_Case').getRecordTypeId(),
            ContactId = customer.Id, AccountId = customer.AccountId, Subject = 'Where is my order?', Status = 'New', Origin = 'Voice', // the org's work-order flow cannot run in tests for other origins
            Case_Category__c = category, Sub_Category__c = subCategory);
    }

    private static Case testCase() {
        return [SELECT Id, CaseNumber, Status, Order__c, Order_ID__c, Product_Batch__c, OwnerId FROM Case WHERE Subject = 'Where is my order?' LIMIT 1];
    }

    private static WDR_Phone_Call__c theCall(Id callId) {
        return [
            SELECT Id, WDR_Status__c, WDR_Attempts__c, WDR_Next_Attempt_At__c, WDR_Outcome__c, WDR_Questions__c, WDR_Case__c, WDR_Customer__c,
                WDR_Identity_Confirmed__c, WDR_Transcript__c, WDR_Phone__c
            FROM WDR_Phone_Call__c WHERE Id = :callId
        ];
    }

    /** Queues a call for the test case, lets the gateway take it and connects it. */
    private static WDR_PhoneService.CallContext connected(String extraQuestion) {
        WDR_PhoneService.QueueResult queued = WDR_PhoneService.queueCall(testCase().Id, extraQuestion, true);
        System.assert(queued.queued, queued.message);
        WDR_PhoneService.DialRequest request = WDR_PhoneService.nextCall();
        System.assertEquals(queued.callId, request.id);
        return WDR_PhoneService.startCall(SESSION, 'sid-out', null, request.id);
    }

    @IsTest
    static void knownCallerLogsACaseAfterConfirmingTheName() {
        WDR_PhoneService.CallContext context = WDR_PhoneService.startCall(SESSION, 'sid-1', '09812345678', null);
        System.assertEquals('single', context.match);
        System.assertEquals('Asha', context.firstName);
        System.assertEquals('Inbound', context.direction);
        // customer data stays closed until the name is confirmed
        Boolean blocked = false;
        try {
            WDR_VoiceService.profileSummary(context.verificationId, context.customerId, SESSION);
        } catch (WDR_VoiceService.VoiceException expected) {
            blocked = true;
        }
        System.assert(blocked, 'no data before the name is confirmed');
        System.assert(WDR_PhoneService.confirmIdentity(context.callId).confirmed);
        WDR_VoiceService.CaseResult logged = WDR_PhoneService.createCase(context.callId, null, 'damaged_or_defective', null, 'Shampoo bottle leaking',
            'The bottle leaks', null, null, 'Negative', false);
        System.assert(logged.created, logged.message);
        System.assert(!logged.message.contains('photo'), 'there is no screen on a phone call');
        Case saved = [SELECT ContactId, Origin, Description, Case_Category__c FROM Case WHERE CaseNumber = :logged.caseNumber];
        System.assertEquals(contactNamed('Asha').Id, saved.ContactId);
        System.assertEquals('Voice', saved.Origin);
        System.assert(!saved.Description.contains('OTP'), saved.Description);
        System.assert(saved.Description.contains('phone assistant'), saved.Description);
        WDR_PhoneService.FinishResult finished = WDR_PhoneService.finishCall(context.callId, 'Caller: hello', 42, 'completed');
        System.assertEquals('Completed', finished.status);
        System.assertEquals(new List<String>{ logged.caseNumber }, finished.cases);
        System.assertEquals('Completed', WDR_PhoneService.finishCall(context.callId, 'again', 1, 'x').status, 'finishing twice changes nothing');
        System.assertEquals('Caller: hello', theCall(context.callId).WDR_Transcript__c);
    }

    @IsTest
    static void unknownCallerStillGetsACase() {
        WDR_PhoneService.CallContext context = WDR_PhoneService.startCall(SESSION, 'sid-2', '+919000000001', null);
        System.assertEquals('none', context.match);
        System.assert(!WDR_PhoneService.confirmIdentity(context.callId).confirmed);
        System.assert(!WDR_PhoneService.confirmName(context.callId, 'Somebody').confirmed);
        System.assertEquals(null, WDR_PhoneService.createCase(context.callId, null, 'nonsense', 'Kiran', 's', 'd', null, null, null, false).caseNumber);
        WDR_VoiceService.CaseResult logged = WDR_PhoneService.createCase(context.callId, null, 'order_not_delivered', 'Kiran Shah', 'Order not delivered',
            'My order has not come', '205', 'AB12', 'Neutral', false);
        System.assert(logged.created, logged.message);
        Case saved = [SELECT ContactId, SuppliedName, SuppliedPhone, Description, Origin FROM Case WHERE CaseNumber = :logged.caseNumber];
        System.assertEquals(null, saved.ContactId);
        System.assertEquals('Kiran Shah', saved.SuppliedName);
        System.assertEquals('9000000001', saved.SuppliedPhone);
        System.assert(saved.Description.contains('205') && saved.Description.contains('AB12'), saved.Description);
        WDR_VoiceService.CaseResult again = WDR_PhoneService.createCase(context.callId, null, 'order_not_delivered', 'Kiran Shah', 'x', 'y', null, null, null, false);
        System.assert(again.duplicate && !again.created);
        System.assertEquals(logged.caseNumber, again.caseNumber);
    }

    @IsTest
    static void familyNumberNeedsTheRightName() {
        WDR_PhoneService.CallContext context = WDR_PhoneService.startCall(SESSION, 'sid-3', FAMILY_MOBILE, null);
        System.assertEquals('several', context.match);
        System.assertEquals(null, context.firstName);
        System.assert(!WDR_PhoneService.confirmIdentity(context.callId).confirmed, 'a plain yes is not enough');
        WDR_PhoneService.IdentityResult vague = WDR_PhoneService.confirmName(context.callId, 'Kumar');
        System.assert(!vague.confirmed);
        System.assert(!vague.message.contains('Meena') && !vague.message.contains('Ravi'), 'names on the number are not given away');
        WDR_PhoneService.IdentityResult meena = WDR_PhoneService.confirmName(context.callId, 'I am Meena');
        System.assert(meena.confirmed);
        System.assertEquals(contactNamed('Meena').Id, meena.customerId);
        System.assertEquals(meena.customerId, theCall(context.callId).WDR_Customer__c);
    }

    @IsTest
    static void aDifferentNameWithdrawsAnEarlierYes() {
        WDR_PhoneService.CallContext context = WDR_PhoneService.startCall(SESSION, 'sid-5', MOBILE, null);
        System.assert(WDR_PhoneService.confirmIdentity(context.callId).confirmed);
        WDR_PhoneService.IdentityResult other = WDR_PhoneService.confirmName(context.callId, 'Rohan');
        System.assert(other.otherPerson && !other.confirmed);
        Boolean blocked = false;
        try {
            WDR_VoiceService.profileSummary(context.verificationId, context.customerId, SESSION);
        } catch (WDR_VoiceService.VoiceException expected) {
            blocked = true;
        }
        System.assert(blocked, 'the profile is closed again');
        WDR_VoiceService.CaseResult logged = WDR_PhoneService.createCase(context.callId, context.customerId, 'other', 'Rohan', 's', 'd', null, null, null, false);
        System.assertEquals(null, [SELECT ContactId FROM Case WHERE CaseNumber = :logged.caseNumber].ContactId, 'not logged on the other customer');
    }

    @IsTest
    static void nameGuessingIsLimited() {
        WDR_PhoneService.CallContext context = WDR_PhoneService.startCall(SESSION, 'sid-4', FAMILY_MOBILE, null);
        for (String guess : new List<String>{ 'Anil', 'Sunil', 'Vimal' }) {
            System.assert(!WDR_PhoneService.confirmName(context.callId, guess).confirmed);
        }
        System.assert(!WDR_PhoneService.confirmName(context.callId, 'Meena').confirmed, 'locked after three wrong names');
    }

    @IsTest
    static void missingDetailsPerCategory() {
        System.assertEquals('order_number', keys(new Case(Case_Category__c = 'Returns & Refunds')));
        System.assertEquals('order_number,batch_code', keys(new Case(Case_Category__c = 'Product Issue', Sub_Category__c = 'Quality Issue')));
        System.assertEquals('batch_code', keys(new Case(Case_Category__c = 'Product Issue', Sub_Category__c = 'Expired Product', Order_ID__c = '1')));
        System.assertEquals('', keys(new Case(Case_Category__c = 'General Inquiry')));
        System.assertEquals('', keys(new Case(Case_Category__c = 'Order & Delivery', Order_ID__c = '00000100')));
    }

    private static String keys(Case c) {
        List<String> found = new List<String>();
        for (WDR_PhoneService.Question q : WDR_PhoneService.openQuestions(c)) {
            found.add(q.key);
        }
        return String.join(found, ',');
    }

    @IsTest
    static void callBackFillsTheMissingOrder() {
        Order o = [SELECT Id, OrderNumber FROM Order LIMIT 1];
        WDR_PhoneService.CallContext context = connected('Is the address still the same?');
        System.assertEquals('Outbound', context.direction);
        System.assertEquals('Asha', context.firstName);
        System.assertEquals(2, context.questions.size());
        System.assert(context.brief.contains('order_number'));
        Boolean blocked = false;
        try {
            WDR_PhoneService.saveAnswer(context.callId, 'order_number', o.OrderNumber);
        } catch (WDR_PhoneService.PhoneException expected) {
            blocked = true;
        }
        System.assert(blocked, 'nothing is saved before the name is confirmed');
        WDR_PhoneService.confirmIdentity(context.callId);
        System.assert(!WDR_PhoneService.saveAnswer(context.callId, 'order_number', '99999999').saved, 'an order of someone else is refused');
        System.assert(!WDR_PhoneService.saveAnswer(context.callId, 'order_number', '').saved);
        System.assert(!WDR_PhoneService.saveAnswer(context.callId, 'priority', 'Critical').saved, 'only the open questions can be answered');
        WDR_PhoneService.AnswerResult saved = WDR_PhoneService.saveAnswer(context.callId, 'order_number', String.valueOf(Integer.valueOf(o.OrderNumber)));
        System.assert(saved.saved, saved.message);
        System.assert(saved.remaining.contains('address'));
        System.assert(String.isBlank(WDR_PhoneService.saveAnswer(context.callId, 'other_details', 'Yes, same address').remaining));
        WDR_PhoneService.FinishResult finished = WDR_PhoneService.finishCall(context.callId, 'Caller: 205', 30, 'completed');
        System.assertEquals('Completed', finished.status);
        Case after = testCase();
        System.assertEquals(o.Id, after.Order__c);
        System.assertEquals(o.OrderNumber, after.Order_ID__c);
        System.assert([SELECT COUNT() FROM CaseComment WHERE ParentId = :after.Id] >= 3, 'answers and transcript are on the case');
    }

    @IsTest
    static void waitingCaseAsksWhatTheTeamAskedAndGoesBackToWorking() {
        Case c = testCase();
        insert new EmailMessage(ParentId = c.Id, Incoming = false, Subject = 'Re', TextBody = 'Please confirm the delivery address for this order so that we can send it again.\nOn Monday someone wrote:\n> old',
            MessageDate = System.now(), Status = '3');
        update new Case(Id = c.Id, Status = 'Waiting on Customer', Order_ID__c = '00000001');
        WDR_PhoneService.CallContext context = connected(null);
        System.assertEquals('requested_info', context.questions[0].key);
        System.assert(context.questions[0].ask.contains('delivery address') && !context.questions[0].ask.contains('old'));
        WDR_PhoneService.confirmIdentity(context.callId);
        System.assert(WDR_PhoneService.saveAnswer(context.callId, 'requested_info', 'Same address').saved);
        System.assertEquals('Working', testCase().Status);
    }

    @IsTest
    static void unknownBatchIsNotedNotLinked() {
        update new Case(Id = testCase().Id, Case_Category__c = 'Product Issue', Sub_Category__c = 'Quality Issue', Order_ID__c = '1');
        WDR_PhoneService.CallContext context = connected(null);
        WDR_PhoneService.confirmIdentity(context.callId);
        System.assert(!WDR_PhoneService.saveAnswer(context.callId, 'batch_code', 'yes').saved, 'a yes is not a batch code');
        WDR_PhoneService.AnswerResult saved = WDR_PhoneService.saveAnswer(context.callId, 'batch_code', 'zz-000');
        System.assert(saved.saved);
        System.assertEquals(null, testCase().Product_Batch__c);
    }

    @IsTest
    static void missedCallsRetryThenGoToAPerson() {
        WDR_PhoneService.QueueResult queued = WDR_PhoneService.queueCall(testCase().Id, null, true);
        System.assert(!WDR_PhoneService.queueCall(testCase().Id, null, true).queued, 'one open call per case');
        for (Integer attempt = 1; attempt <= WDR_PhoneService.MAX_CALL_ATTEMPTS; attempt++) {
            WDR_PhoneService.DialRequest request = WDR_PhoneService.nextCall();
            System.assertEquals(MOBILE, request.phone);
            WDR_PhoneService.markDialed(request.id, 'sid-' + attempt);
            System.assertEquals(null, WDR_PhoneService.nextCall(), 'a call is taken once');
            String status = WDR_PhoneService.markMissed(request.id, 'no-answer', null);
            System.assertEquals(attempt < WDR_PhoneService.MAX_CALL_ATTEMPTS ? 'Queued' : 'Needs Person', status);
            System.assertEquals(null, WDR_PhoneService.nextCall(), 'a retry waits');
            update new WDR_Phone_Call__c(Id = request.id, WDR_Next_Attempt_At__c = System.now().addMinutes(-1));
        }
        System.assertEquals(3, theCall(queued.callId).WDR_Attempts__c);
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhatId = :testCase().Id AND Subject LIKE 'Contact customer%']);
        System.assertEquals('Needs Person', WDR_PhoneService.markMissed(queued.callId, 'no-answer', null), 'a late status changes nothing');
    }

    @IsTest
    static void unansweredQuestionsAreRetriedAndDeclinedOnesAreNot() {
        WDR_PhoneService.CallContext context = connected(null);
        System.assert(WDR_PhoneService.closeQuestion(context.callId, null, 'call_later').saved);
        System.assertEquals('Queued', WDR_PhoneService.finishCall(context.callId, 'Caller: later', 9, 'caller hung up').status);
        update new WDR_Phone_Call__c(Id = context.callId, WDR_Next_Attempt_At__c = System.now().addMinutes(-1));
        WDR_PhoneService.DialRequest again = WDR_PhoneService.nextCall();
        System.assertEquals(context.callId, again.id);
        WDR_PhoneService.startCall('phone-test-2', 'sid-again', null, again.id);
        System.assert(!WDR_PhoneService.closeQuestion(context.callId, null, 'whatever').saved);
        System.assert(WDR_PhoneService.closeQuestion(context.callId, null, 'declined').saved);
        System.assertEquals('Needs Person', WDR_PhoneService.finishCall(context.callId, 'Caller: no', 9, 'completed').status);
        System.assert(theCall(context.callId).WDR_Transcript__c.contains('Caller: later'), 'every attempt is kept');
    }

    @IsTest
    static void customerWithoutTheDetailCompletesTheCall() {
        WDR_PhoneService.CallContext context = connected(null);
        WDR_PhoneService.confirmIdentity(context.callId);
        System.assert(!WDR_PhoneService.closeQuestion(context.callId, 'batch_code', 'not_available').saved);
        System.assert(WDR_PhoneService.closeQuestion(context.callId, 'order_number', 'not_available').saved);
        System.assertEquals('Completed', WDR_PhoneService.finishCall(context.callId, 't', 9, 'completed').status);
        System.assert(!WDR_PhoneService.queueCall(testCase().Id, null, false).queued, 'no second automatic call within a day');
    }

    @IsTest
    static void queueingRules() {
        Contact noPhone = contactNamed('Nophone');
        Case unreachable = newCase(noPhone, 'Order & Delivery', 'Order Not Delivered');
        Case complete = newCase(contactNamed('Asha'), 'General Inquiry', 'Product Information');
        insert new List<Case>{ unreachable, complete };
        System.assert(!WDR_PhoneService.queueCall(unreachable.Id, null, true).queued);
        System.assert(!WDR_PhoneService.queueCall(complete.Id, null, true).queued, 'nothing to ask');
        System.assert(WDR_Phone_QueueCall.run(new List<Id>{ testCase().Id })[0].contains('queued'));
        // the detail arrives before the call
        update new Case(Id = testCase().Id, Order_ID__c = '00000001');
        System.assertEquals(null, WDR_PhoneService.nextCall());
        System.assertEquals(1, [SELECT COUNT() FROM WDR_Phone_Call__c WHERE WDR_Case__c = :testCase().Id AND WDR_Status__c = 'Completed']);
        update new Case(Id = testCase().Id, Status = 'Closed');
        System.assert(!WDR_PhoneService.queueCall(testCase().Id, 'x', true).queued);
    }

    @IsTest
    static void blockedAndLostCalls() {
        WDR_PhoneService.QueueResult queued = WDR_PhoneService.queueCall(testCase().Id, null, true);
        WDR_PhoneService.nextCall();
        Test.setCreatedDate(queued.callId, System.now().addHours(-3));
        System.assertEquals('Blocked', WDR_PhoneService.markMissed(queued.callId, 'blocked', 'not approved'));
        Boolean refused = false;
        try {
            WDR_PhoneService.startCall(SESSION, 's', null, queued.callId);
        } catch (WDR_PhoneService.PhoneException expected) {
            refused = true;
        }
        System.assert(refused, 'only a call being dialled can connect');
        for (String bad : new List<String>{ null, 'abc', contactNamed('Asha').Id }) {
            try {
                WDR_PhoneService.markDialed(bad, 'x');
                System.assert(false, 'expected a refusal');
            } catch (WDR_PhoneService.PhoneException expected) {
                System.assertEquals('Unknown call.', expected.getMessage());
            }
        }
    }

    private static Map<String, Object> post(String path, Map<String, Object> body, Integer expectedStatus) {
        RestContext.request = new RestRequest();
        RestContext.response = new RestResponse();
        RestContext.request.requestURI = '/services/apexrest/wdr-phone/v1/' + path;
        RestContext.request.requestBody = body == null ? null : Blob.valueOf(JSON.serialize(body));
        WDR_PhoneRest.post();
        System.assertEquals(expectedStatus, RestContext.response.statusCode ?? 200, RestContext.response.responseBody.toString());
        return (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
    }

    @IsTest
    static void restEndpoints() {
        System.assertEquals(null, post('next', null, 200).get('call'));
        WDR_PhoneService.queueCall(testCase().Id, null, true);
        Map<String, Object> call = (Map<String, Object>) post('next', new Map<String, Object>(), 200).get('call');
        String callId = (String) call.get('id');
        post('dialed', new Map<String, Object>{ 'callId' => callId, 'callSid' => 'sid' }, 200);
        System.assertEquals('Asha', post('start', new Map<String, Object>{ 'callId' => callId, 'sessionKey' => SESSION }, 200).get('firstName'));
        System.assertEquals(true, post('identity', new Map<String, Object>{ 'callId' => callId }, 200).get('confirmed'));
        System.assertEquals('In Progress', post('missed', new Map<String, Object>{ 'callId' => callId, 'status' => 'completed' }, 200).get('status'));
        System.assertEquals('Queued', post('finish', new Map<String, Object>{ 'callId' => callId, 'transcript' => 't', 'seconds' => 5, 'outcome' => 'o' }, 200).get('status'));
        post('identity', new Map<String, Object>{ 'callId' => 'nope' }, 400);
        post('other', new Map<String, Object>(), 404);
    }

    @IsTest
    static void actionWrappers() {
        WDR_PhoneService.CallContext context = WDR_PhoneService.startCall(SESSION, 'sid', MOBILE, null);
        WDR_Phone_ConfirmName.Request name = new WDR_Phone_ConfirmName.Request();
        name.phoneCallId = context.callId;
        name.nameSaid = 'Asha';
        System.assert(WDR_Phone_ConfirmName.run(new List<WDR_Phone_ConfirmName.Request>{ name })[0].confirmed);
        WDR_Phone_CreateCase.Request create = new WDR_Phone_CreateCase.Request();
        create.phoneCallId = context.callId;
        create.customerId = '';
        create.category = 'other';
        create.issueSummary = 'Question';
        create.customerWords = 'A question';
        System.assert(WDR_Phone_CreateCase.run(new List<WDR_Phone_CreateCase.Request>{ create })[0].created);
        WDR_Phone_SaveAnswer.Request answer = new WDR_Phone_SaveAnswer.Request();
        answer.phoneCallId = context.callId;
        System.assert(WDR_Phone_SaveAnswer.run(new List<WDR_Phone_SaveAnswer.Request>{ answer })[0].message.contains('not an outgoing call'));
        WDR_Phone_CloseQuestion.Request close = new WDR_Phone_CloseQuestion.Request();
        close.phoneCallId = context.callId;
        close.reason = 'declined';
        System.assert(WDR_Phone_CloseQuestion.run(new List<WDR_Phone_CloseQuestion.Request>{ close })[0].message.contains('not an outgoing call'));
    }

    @IsTest
    static void caseButton() {
        WDR_PhoneCallController.Preview before = WDR_PhoneCallController.preview(testCase().Id);
        System.assertEquals(1, before.questions.size());
        System.assert(WDR_PhoneCallController.callCustomer(testCase().Id, 'Anything else?').queued);
        System.assertEquals('Queued', WDR_PhoneCallController.preview(testCase().Id).calls[0].status);
    }
}
