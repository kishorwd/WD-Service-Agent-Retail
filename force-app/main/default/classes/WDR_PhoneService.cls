/**
 * WD Retail phone agent: phone calls in both directions (Exotel line, voice-gateway-phone).
 *
 * Incoming: the caller's number is matched to customer profiles (Contact.MobilePhone). Customer data flows only after
 * the person confirms the name on the profile. An unknown caller can still log a request; the team matches it later.
 * Outgoing: a call is queued for a case when a required detail is missing, the case waits on the customer, or a user
 * asks for it. The agent asks the open questions and saves each answer in an approved field only.
 *
 * Identity on the phone is "registered number + name confirmed", which is weaker than the portal's OTP because caller
 * numbers can be faked. The confirmed call gets a WDR_Voice_Verification__c, so the existing WDR_Voice_* actions work
 * and re-check it exactly as they do for the portal.
 *
 * Runs without sharing because the caller is a customer, not a Salesforce user. The REST service and the actions are
 * limited by class access; the case button goes through WDR_PhoneCallController, which checks the user's own access.
 */
public without sharing class WDR_PhoneService {
    public static final Integer MAX_CALL_ATTEMPTS = 3;
    public static final Integer MAX_NAME_ATTEMPTS = 3;
    public static final Integer RETRY_MINUTES = 120;
    /** A call still "Dialing" or "In Progress" after this long was lost (the gateway stopped). */
    public static final Integer LOST_AFTER_MINUTES = 30;
    public static final String NOT_AVAILABLE = 'Customer does not have it';
    private static final String PHOTO_HINT = ' Suggest the caller adds a photo with the Add photo button on screen.';
    private static final Set<String> OPEN_STATUSES = new Set<String>{ 'Queued', 'Dialing', 'In Progress' };

    private static final Set<String> ORDER_CATEGORIES = new Set<String>{
        'Order & Delivery', 'Returns & Refunds', 'Returns & Replacement', 'Wrong/Missing Item', 'Logistics'
    };
    private static final Set<String> BATCH_CATEGORIES = new Set<String>{
        'Product Quality', 'Product Safety', 'Packaging Defect', 'Expiry/Shelf-Life'
    };
    private static final Set<String> BATCH_SUB_CATEGORIES = new Set<String>{
        'Damaged Product', 'Expired Product', 'Quality Issue', 'Packaging Defect', 'Product Quality Issue'
    };

    /** A failure whose message is safe for the agent, the gateway or the user to see. */
    public class PhoneException extends Exception {}

    /** One thing to ask on an outgoing call. */
    public class Question {
        public String key;
        public String ask;
        public String answer;
        public Question(String key, String ask) {
            this.key = key;
            this.ask = ask;
        }
    }

    // ------------------------------------------------------------------ a call connects

    /** What the gateway and the agent know about a connected call. */
    public class CallContext {
        public Id callId;
        public String callName;
        public String direction;
        /** single, several or none: customer profiles on the number */
        public String match;
        public String firstName;
        public Id customerId;
        public Id verificationId;
        public Boolean identityConfirmed = false;
        public List<Question> questions = new List<Question>();
        /** for the agent, used only after the name is confirmed */
        public String brief;
    }

    /**
     * Registers a connected call.
     * @param sessionKey gateway session
     * @param callSid Exotel call id
     * @param phone the caller's number (incoming)
     * @param callId the queued call (outgoing); blank for an incoming call
     */
    public static CallContext startCall(String sessionKey, String callSid, String phone, String callId) {
        return String.isBlank(callId) ? startIncoming(sessionKey, callSid, phone) : startOutgoing(sessionKey, callSid, callId);
    }

    private static CallContext startIncoming(String sessionKey, String callSid, String phone) {
        String digits = lastTenDigits(phone);
        List<Contact> customers = digits == null ? new List<Contact>() : customersForMobile(digits);
        WDR_Phone_Call__c call = new WDR_Phone_Call__c(
            WDR_Direction__c = 'Inbound', WDR_Status__c = 'In Progress', WDR_Phone__c = digits ?? clip(phone, 40),
            WDR_Session_Key__c = clip(sessionKey, 64), WDR_Exotel_Call_Sid__c = clip(callSid, 64), WDR_Started_At__c = System.now());
        if (!customers.isEmpty()) {
            WDR_Voice_Verification__c verification = newVerification(digits, customers, sessionKey);
            insert verification;
            call.WDR_Verification__c = verification.Id;
            if (customers.size() == 1) {
                call.WDR_Customer__c = customers[0].Id;
            }
        }
        insert call;
        CallContext context = describe(loadCall(call.Id));
        context.match = customers.isEmpty() ? 'none' : (customers.size() == 1 ? 'single' : 'several');
        context.firstName = customers.size() == 1 ? firstName(customers[0]) : null;
        return context;
    }

    private static CallContext startOutgoing(String sessionKey, String callSid, String callId) {
        WDR_Phone_Call__c call = loadCall(callId);
        if (call.WDR_Direction__c != 'Outbound' || call.WDR_Status__c != 'Dialing') {
            throw new PhoneException('This call is not being dialled.');
        }
        Contact customer = [SELECT Id, Name, FirstName, MobilePhone FROM Contact WHERE Id = :call.WDR_Customer__c WITH SYSTEM_MODE];
        WDR_Voice_Verification__c verification = newVerification(call.WDR_Phone__c, new List<Contact>{ customer }, sessionKey);
        insert verification;
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Status__c = 'In Progress', WDR_Started_At__c = System.now(),
            WDR_Session_Key__c = clip(sessionKey, 64), WDR_Verification__c = verification.Id, WDR_Identity_Confirmed__c = false,
            WDR_Exotel_Call_Sid__c = clip(callSid, 64) ?? call.WDR_Exotel_Call_Sid__c);
        CallContext context = describe(loadCall(call.Id));
        context.match = 'single';
        context.firstName = firstName(customer);
        return context;
    }

    /** Unverified until the person confirms the name; no OTP is ever issued on the phone. */
    private static WDR_Voice_Verification__c newVerification(String digits, List<Contact> customers, String sessionKey) {
        List<String> ids = new List<String>();
        for (Contact customer : customers) {
            ids.add(customer.Id);
        }
        return new WDR_Voice_Verification__c(WDR_Mobile__c = digits, WDR_Attempts__c = 0, WDR_Verified__c = false,
            WDR_Customer_Ids__c = String.join(ids, ','), WDR_Session_Key__c = clip(sessionKey, 64));
    }

    private static CallContext describe(WDR_Phone_Call__c call) {
        CallContext context = new CallContext();
        context.callId = call.Id;
        context.callName = call.Name;
        context.direction = call.WDR_Direction__c;
        context.customerId = call.WDR_Customer__c;
        context.verificationId = call.WDR_Verification__c;
        context.identityConfirmed = call.WDR_Identity_Confirmed__c;
        context.questions = questionsOf(call);
        if (call.WDR_Case__c != null) {
            List<String> parts = new List<String>{ 'Case ' + call.WDR_Case__r.CaseNumber + ', "' + brandSafe(call.WDR_Case__r.Subject) + '".' };
            for (Question q : context.questions) {
                if (q.answer == null) {
                    parts.add('Question ' + q.key + ': ' + q.ask + '.');
                }
            }
            context.brief = String.join(parts, ' ');
        }
        return context;
    }

    // ------------------------------------------------------------------ identity

    /** Result of a name check. */
    public class IdentityResult {
        public Boolean confirmed = false;
        /** the person gave a name that is not on this number */
        public Boolean otherPerson = false;
        public Id customerId;
        public String customerName;
        public String message;
    }

    /** The person said yes to "Am I speaking with ...?" (one profile on the number). */
    public static IdentityResult confirmIdentity(String callId) {
        WDR_Phone_Call__c call = requireActive(callId);
        IdentityResult result = new IdentityResult();
        List<Contact> customers = profilesOf(call);
        if (customers.size() != 1) {
            result.message = 'Ask the caller for their name.';
            return result;
        }
        return confirmed(call, customers[0]);
    }

    /**
     * The person said their name: it must match a profile on this number.
     * The profile names are never returned, so a caller cannot fish for them.
     */
    public static IdentityResult confirmName(String callId, String nameSaid) {
        WDR_Phone_Call__c call = requireActive(callId);
        IdentityResult result = new IdentityResult();
        List<Contact> customers = profilesOf(call);
        if (customers.isEmpty()) {
            result.message = 'This number has no customer profile. Do not ask again; you can still log a request with create_case.';
            return result;
        }
        WDR_Voice_Verification__c verification = [
            SELECT Id, WDR_Attempts__c FROM WDR_Voice_Verification__c WHERE Id = :call.WDR_Verification__c WITH SYSTEM_MODE
        ];
        Integer attempts = (verification.WDR_Attempts__c ?? 0).intValue();
        if (attempts >= MAX_NAME_ATTEMPTS) {
            result.message = 'The name could not be matched. Do not try again; offer to log a request for the team to call back.';
            return result;
        }
        String said = (nameSaid ?? '').toLowerCase().replaceAll('[^a-z ]', ' ').normalizeSpace();
        List<Contact> matches = new List<Contact>();
        for (Contact customer : customers) {
            if (nameMatches(customer.Name, said)) {
                matches.add(customer);
            }
        }
        if (matches.size() == 1) {
            return confirmed(call, matches[0]);
        }
        // a different name also withdraws an earlier "yes": from here on nothing of the profile can be read or changed
        update new WDR_Voice_Verification__c(Id = verification.Id, WDR_Attempts__c = attempts + 1, WDR_Verified__c = false);
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Identity_Confirmed__c = false,
            WDR_Customer__c = call.WDR_Direction__c == 'Outbound' || customers.size() == 1 ? customers[0].Id : null);
        result.otherPerson = matches.isEmpty() && customers.size() == 1;
        result.message = matches.size() > 1
            ? 'Several profiles fit. Ask for the full name on the profile.'
            : (result.otherPerson
                ? 'This is someone else, not the customer on this number. Share nothing from the profile. '
                    + (call.WDR_Direction__c == 'Outbound' ? 'Call close_question with wrong_person, apologise and say goodbye.' : 'You can still log their request with create_case.')
                : 'That name is not on this number. Ask once for the full name on the profile, or offer to log a request without it.');
        return result;
    }

    private static IdentityResult confirmed(WDR_Phone_Call__c call, Contact customer) {
        update new WDR_Voice_Verification__c(Id = call.WDR_Verification__c, WDR_Verified__c = true, WDR_Verified_At__c = System.now(),
            WDR_Selected_Customer__c = customer.Id);
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Identity_Confirmed__c = true, WDR_Customer__c = customer.Id);
        IdentityResult result = new IdentityResult();
        result.confirmed = true;
        result.customerId = customer.Id;
        result.customerName = customer.Name;
        result.message = 'Confirmed: the caller is ' + customer.Name + '. Go straight on with what they need.';
        return result;
    }

    // ------------------------------------------------------------------ cases created on a call

    /**
     * Logs a request. A confirmed customer gets the same case as on the portal; anyone else gets a case with the name
     * and number only, for the team to match.
     */
    public static WDR_VoiceService.CaseResult createCase(String callId, String customerId, String categoryKey, String callerName, String summary,
            String details, String orderNumber, String batchCode, String sentiment, Boolean allowDuplicate) {
        WDR_Phone_Call__c call = requireActive(callId);
        WDR_VoiceService.CaseResult result;
        if (call.WDR_Identity_Confirmed__c) {
            result = WDR_VoiceService.createCase(call.WDR_Verification__c, customerId ?? call.WDR_Customer__c, categoryKey, summary, details,
                orderNumber, batchCode, sentiment, allowDuplicate, call.WDR_Session_Key__c);
            result.message = (result.message ?? '').replace(PHOTO_HINT, '');
            if (result.created) {
                Case saved = [SELECT Id, Description FROM Case WHERE CaseNumber = :result.caseNumber WITH SYSTEM_MODE LIMIT 1];
                // the shared case builder describes the portal's OTP check, which is not what happened here
                update new Case(Id = saved.Id, Description = (saved.Description ?? '')
                    .replace('voice assistant on', 'phone assistant on')
                    .replace('after OTP verification of the registered mobile', 'on a call from the registered mobile, name confirmed by the caller,'));
                update new WDR_Phone_Call__c(Id = call.Id, WDR_Case__c = saved.Id);
            }
            return result;
        }
        return createGuestCase(call, categoryKey, callerName, summary, details, orderNumber, batchCode, sentiment, allowDuplicate);
    }

    private static WDR_VoiceService.CaseResult createGuestCase(WDR_Phone_Call__c call, String categoryKey, String callerName, String summary,
            String details, String orderNumber, String batchCode, String sentiment, Boolean allowDuplicate) {
        WDR_VoiceService.CaseResult result = new WDR_VoiceService.CaseResult();
        WDR_VoiceService.Category category = WDR_VoiceService.categoryOf(categoryKey);
        if (category == null) {
            result.message = 'Unknown category. Use exactly one of: ' + WDR_VoiceService.categoryKeys() + '.';
            return result;
        }
        if (call.WDR_Case__c != null && allowDuplicate != true) {
            result.duplicate = true;
            result.caseNumber = call.WDR_Case__r.CaseNumber;
            result.message = 'Request ' + result.caseNumber + ' was already logged in this call. Tell the caller its number.';
            return result;
        }
        String extra = (String.isBlank(callerName) ? '' : '\nCaller gave the name: ' + callerName)
            + (String.isBlank(orderNumber) ? '' : '\nOrder number the caller gave (not checked): ' + orderNumber)
            + (String.isBlank(batchCode) ? '' : '\nBatch code the caller gave (not checked): ' + batchCode);
        Case newCase = WDR_VoiceService.buildCase(new Contact(MobilePhone = call.WDR_Phone__c), category, summary, details, null, null, sentiment);
        newCase.Description = ('Logged by the ' + WDR_VoiceService.BRAND + ' phone assistant on ' + System.now().format('dd MMM yyyy', WDR_VoiceService.TIME_ZONE)
            + '. The caller was not matched to a customer profile; please match by the phone number.\n\nCaller said: ' + (details ?? summary ?? '') + extra).left(32000);
        newCase.SuppliedName = clip(callerName, 80);
        newCase.SuppliedPhone = clip(call.WDR_Phone__c, 40);
        insert newCase;
        Case saved = [SELECT Id, CaseNumber, Subject FROM Case WHERE Id = :newCase.Id WITH SYSTEM_MODE];
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Case__c = saved.Id);
        WDR_VoiceService.emit(call.WDR_Session_Key__c, 'case_created', new Map<String, Object>{ 'number' => saved.CaseNumber, 'subject' => saved.Subject }, saved.Id);
        result.created = true;
        result.caseNumber = saved.CaseNumber;
        result.message = 'Logged request ' + saved.CaseNumber + ' for ' + category.spoken + ', with the caller\'s number. '
            + 'Read out the case number digit by digit and say the team will contact them on this number. Do not promise a time.';
        return result;
    }

    // ------------------------------------------------------------------ answers on an outgoing call

    /** Result of saving an answer or closing a question. */
    public class AnswerResult {
        public Boolean saved = false;
        /** what is still to ask; blank when all is done */
        public String remaining;
        public String message;
    }

    /**
     * Saves one confirmed answer. Only the order link, the batch link and the customer's own words can be written.
     */
    public static AnswerResult saveAnswer(String callId, String key, String answer) {
        WDR_Phone_Call__c call = requireOutgoing(callId, true);
        List<Question> questions = questionsOf(call);
        Question asked = questionFor(questions, key);
        AnswerResult result = new AnswerResult();
        if (asked == null) {
            result.message = 'There is no open question with that key. Use one of: ' + openKeys(questions) + '.';
            result.remaining = remainingText(questions);
            return result;
        }
        String value = (answer ?? '').normalizeSpace();
        if (String.isBlank(value)) {
            result.message = 'Ask the question and save what the customer says.';
            result.remaining = remainingText(questions);
            return result;
        }
        Case change = new Case(Id = call.WDR_Case__c);
        String note;
        if (asked.key == 'order_number') {
            Order found = orderFor(call.WDR_Customer__c, value);
            if (found == null) {
                result.message = 'No order ' + value + ' is on this customer\'s profile. Ask them to check the number, or use not_available if they cannot find it.';
                result.remaining = remainingText(questions);
                return result;
            }
            change.Order__c = found.Id;
            change.Order_ID__c = found.OrderNumber;
            value = found.OrderNumber;
            note = 'Order number ' + value + ' (linked to the case)';
        } else if (asked.key == 'batch_code') {
            String code = value.toUpperCase().replaceAll('[^A-Z0-9]', '');
            if (!code.containsAny('0123456789')) {
                result.message = 'That is not a batch code. Ask the customer to read the code on the pack, or use not_available.';
                result.remaining = remainingText(questions);
                return result;
            }
            List<Product_Batch__c> batches = [SELECT Id, Batch_Code__c FROM Product_Batch__c WHERE Batch_Code__c = :code WITH SYSTEM_MODE LIMIT 1];
            if (!batches.isEmpty()) {
                change.Product_Batch__c = batches[0].Id;
                value = batches[0].Batch_Code__c;
            }
            note = 'Batch code ' + value + (batches.isEmpty() ? ' (not in the batch list, please check)' : ' (linked to the case)');
        } else {
            note = asked.ask + ': ' + value;
        }
        if (call.WDR_Case__r.Status == 'Waiting on Customer') {
            change.Status = 'Working';
        }
        if (!change.getPopulatedFieldsAsMap().keySet().equals(new Set<String>{ 'Id' })) {
            update change;
        }
        addComment(call, note);
        asked.answer = value.left(1000);
        return answered(call, questions, 'Saved: ' + note + '.');
    }

    /**
     * Ends a question or the whole call-back without an answer.
     * @param reason not_available (one question), declined, wrong_person or call_later (the whole call)
     */
    public static AnswerResult closeQuestion(String callId, String key, String reason) {
        String why = (reason ?? '').trim().toLowerCase();
        WDR_Phone_Call__c call = requireOutgoing(callId, why == 'not_available');
        List<Question> questions = questionsOf(call);
        AnswerResult result = new AnswerResult();
        if (why == 'not_available') {
            Question asked = questionFor(questions, key);
            if (asked == null) {
                result.message = 'There is no open question with that key. Use one of: ' + openKeys(questions) + '.';
                result.remaining = remainingText(questions);
                return result;
            }
            asked.answer = NOT_AVAILABLE;
            addComment(call, asked.ask + ': the customer does not have it');
            return answered(call, questions, 'Noted that the customer does not have it.');
        }
        if (why == 'declined' || why == 'wrong_person') {
            update new WDR_Phone_Call__c(Id = call.Id, WDR_No_Retry__c = true,
                WDR_Outcome__c = why == 'declined' ? 'Customer did not want to continue' : 'Wrong person or number');
            result.saved = true;
            result.remaining = remainingText(questions);
            result.message = 'Noted; we will not call again automatically. Apologise briefly and say goodbye.';
            return result;
        }
        if (why == 'call_later') {
            result.saved = true;
            result.remaining = remainingText(questions);
            result.message = 'Noted. Say we will try again later, without promising a time, and say goodbye.';
            return result;
        }
        result.message = 'Unknown reason. Use not_available, declined, wrong_person or call_later.';
        return result;
    }

    private static AnswerResult answered(WDR_Phone_Call__c call, List<Question> questions, String message) {
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Questions__c = JSON.serialize(questions));
        AnswerResult result = new AnswerResult();
        result.saved = true;
        result.remaining = remainingText(questions);
        result.message = message + (String.isBlank(result.remaining)
            ? ' Everything is answered: thank the customer, say the team will take it forward, and say goodbye.'
            : ' Next, ask: ' + result.remaining);
        return result;
    }

    private static void addComment(WDR_Phone_Call__c call, String note) {
        insert new CaseComment(ParentId = call.WDR_Case__c, IsPublished = false, CommentBody = ('Customer said on the ' + WDR_VoiceService.BRAND
            + ' phone assistant\'s call of ' + System.now().format('dd MMM yyyy', WDR_VoiceService.TIME_ZONE) + ': ' + note).left(3900));
        WDR_VoiceService.emit(call.WDR_Session_Key__c, 'case_updated', new Map<String, Object>{ 'number' => call.WDR_Case__r.CaseNumber, 'note' => note }, call.WDR_Case__c);
    }

    // ------------------------------------------------------------------ queueing an outgoing call

    /** Result of asking for an outgoing call. */
    public class QueueResult {
        @AuraEnabled public Boolean queued = false;
        @AuraEnabled public Id callId;
        @AuraEnabled public String message;
    }

    /**
     * Queues a call to the case's customer when there is something to ask.
     * @param caseId the case
     * @param extraQuestion a question typed by a user, or blank
     * @param byUser true for the case button; automatic requests are skipped when the case had a call in the last day
     */
    public static QueueResult queueCall(Id caseId, String extraQuestion, Boolean byUser) {
        QueueResult result = new QueueResult();
        // locking the case keeps two requests at the same moment from queueing two calls
        List<Case> found = [
            SELECT Id, CaseNumber, IsClosed, Status, ContactId, Case_Category__c, Sub_Category__c, Order__c, Order_ID__c, Product_Batch__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE FOR UPDATE
        ];
        if (found.isEmpty() || found[0].IsClosed) {
            result.message = 'The case is closed.';
            return result;
        }
        Case c = found[0];
        List<Contact> customers = [SELECT Id, MobilePhone FROM Contact WHERE Id = :c.ContactId WITH SYSTEM_MODE];
        String digits = customers.isEmpty() ? null : lastTenDigits(customers[0].MobilePhone);
        if (digits == null) {
            result.message = 'The case has no customer with a 10 digit mobile number.';
            return result;
        }
        for (WDR_Phone_Call__c other : [
            SELECT Id, WDR_Status__c, CreatedDate FROM WDR_Phone_Call__c
            WHERE WDR_Case__c = :c.Id AND WDR_Direction__c = 'Outbound' WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 50
        ]) {
            if (OPEN_STATUSES.contains(other.WDR_Status__c)) {
                result.message = 'A call to this customer is already waiting or in progress.';
                return result;
            }
            if (byUser != true && other.CreatedDate > System.now().addDays(-1)) {
                result.message = 'The customer was already called about this case in the last day.';
                return result;
            }
        }
        List<Question> questions = openQuestions(c);
        if (String.isNotBlank(extraQuestion)) {
            questions.add(new Question('other_details', extraQuestion.normalizeSpace().left(500)));
        }
        if (questions.isEmpty()) {
            result.message = 'Nothing is missing on this case. Type a question to have the customer called.';
            return result;
        }
        WDR_Phone_Call__c call = new WDR_Phone_Call__c(WDR_Direction__c = 'Outbound', WDR_Status__c = 'Queued', WDR_Case__c = c.Id,
            WDR_Customer__c = customers[0].Id, WDR_Phone__c = digits, WDR_Attempts__c = 0, WDR_Next_Attempt_At__c = System.now(),
            WDR_Questions__c = JSON.serialize(questions));
        insert call;
        result.queued = true;
        result.callId = call.Id;
        result.message = 'The call is queued.';
        return result;
    }

    /** What the case still needs from the customer. */
    public static List<Question> openQuestions(Case c) {
        List<Question> questions = new List<Question>();
        Boolean itemProblem = c.Case_Category__c == 'Product Issue' && (c.Sub_Category__c == 'Missing Items' || c.Sub_Category__c == 'Quality Issue');
        if (c.Order__c == null && String.isBlank(c.Order_ID__c) && (ORDER_CATEGORIES.contains(c.Case_Category__c) || itemProblem)) {
            questions.add(new Question('order_number', 'the order number'));
        }
        if (c.Product_Batch__c == null && (BATCH_CATEGORIES.contains(c.Case_Category__c)
                || (c.Case_Category__c == 'Product Issue' && BATCH_SUB_CATEGORIES.contains(c.Sub_Category__c)))) {
            questions.add(new Question('batch_code', 'the batch code printed on the pack, if there is one'));
        }
        if (c.Status == 'Waiting on Customer') {
            String request = latestRequest(c.Id);
            if (String.isNotBlank(request)) {
                questions.add(new Question('requested_info', 'what our team asked for in their last message: ' + request));
            }
        }
        return questions;
    }

    private static String latestRequest(Id caseId) {
        List<EmailMessage> sent = [
            SELECT TextBody FROM EmailMessage WHERE ParentId = :caseId AND Incoming = false
            WITH SYSTEM_MODE ORDER BY MessageDate DESC LIMIT 1
        ];
        return sent.isEmpty() ? null : brandSafe(WDR_VoiceServiceText.newestPart(sent[0].TextBody)).left(400);
    }

    // ------------------------------------------------------------------ the gateway's dialler

    /** A call for the gateway to dial. */
    public class DialRequest {
        public Id id;
        public String name;
        public String phone;
        public String firstName;
    }

    /** Takes the next due call and marks it as being dialled; null when there is none. */
    public static DialRequest nextCall() {
        recoverLostCalls();
        for (Integer i = 0; i < 5; i++) {
            List<WDR_Phone_Call__c> due = [
                SELECT Id FROM WDR_Phone_Call__c
                WHERE WDR_Direction__c = 'Outbound' AND WDR_Status__c = 'Queued' AND WDR_Next_Attempt_At__c <= :System.now()
                WITH SYSTEM_MODE ORDER BY WDR_Next_Attempt_At__c LIMIT 1
            ];
            if (due.isEmpty()) {
                return null;
            }
            Id dueId = due[0].Id;
            WDR_Phone_Call__c locked = [SELECT Id, WDR_Status__c FROM WDR_Phone_Call__c WHERE Id = :dueId WITH SYSTEM_MODE FOR UPDATE];
            if (locked.WDR_Status__c != 'Queued') {
                continue;
            }
            WDR_Phone_Call__c call = loadCall(dueId);
            List<Question> questions = stillOpen(call);
            if (call.WDR_Case__r.IsClosed || String.isBlank(remainingText(questions))) {
                update new WDR_Phone_Call__c(Id = call.Id, WDR_Status__c = 'Completed', WDR_Questions__c = JSON.serialize(questions),
                    WDR_Outcome__c = call.WDR_Case__r.IsClosed ? 'Not called: the case was closed first' : 'Not called: the details were filled in first');
                continue;
            }
            update new WDR_Phone_Call__c(Id = call.Id, WDR_Status__c = 'Dialing', WDR_Attempts__c = (call.WDR_Attempts__c ?? 0) + 1,
                WDR_Questions__c = JSON.serialize(questions), WDR_Exotel_Call_Sid__c = null, WDR_Outcome__c = null);
            DialRequest request = new DialRequest();
            request.id = call.Id;
            request.name = call.Name;
            request.phone = call.WDR_Phone__c;
            request.firstName = firstName(call.WDR_Customer__r);
            return request;
        }
        return null;
    }

    /** Drops questions that someone answered on the case while the call was waiting. */
    private static List<Question> stillOpen(WDR_Phone_Call__c call) {
        List<Question> questions = questionsOf(call);
        for (Question q : questions) {
            Boolean filled = (q.key == 'order_number' && (call.WDR_Case__r.Order__c != null || String.isNotBlank(call.WDR_Case__r.Order_ID__c)))
                || (q.key == 'batch_code' && call.WDR_Case__r.Product_Batch__c != null)
                || (q.key == 'requested_info' && call.WDR_Case__r.Status != 'Waiting on Customer');
            if (q.answer == null && filled) {
                q.answer = 'Already on the case';
            }
        }
        return questions;
    }

    private static void recoverLostCalls() {
        for (WDR_Phone_Call__c lost : [
            SELECT Id FROM WDR_Phone_Call__c
            WHERE WDR_Direction__c = 'Outbound' AND WDR_Status__c IN ('Dialing', 'In Progress')
                AND LastModifiedDate < :System.now().addMinutes(-LOST_AFTER_MINUTES)
            WITH SYSTEM_MODE LIMIT 5
        ]) {
            retryOrHandOver(loadCall(lost.Id), 'The call was lost (gateway stopped)');
        }
    }

    /** Exotel accepted the call. */
    public static void markDialed(String callId, String callSid) {
        WDR_Phone_Call__c call = loadCall(callId);
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Exotel_Call_Sid__c = clip(callSid, 64));
    }

    /** The call did not connect. Ignored when the conversation already took place. */
    public static String markMissed(String callId, String status, String detail) {
        WDR_Phone_Call__c call = loadCall(callId);
        if (call.WDR_Status__c != 'Dialing') {
            return call.WDR_Status__c;
        }
        if (status == 'blocked') {
            update new WDR_Phone_Call__c(Id = call.Id, WDR_Status__c = 'Blocked', WDR_Outcome__c = clip(detail, 255));
            return 'Blocked';
        }
        return retryOrHandOver(call, String.isBlank(detail) ? 'Not answered: ' + status : detail);
    }

    private static String retryOrHandOver(WDR_Phone_Call__c call, String outcome) {
        if (call.WDR_No_Retry__c || (call.WDR_Attempts__c ?? 0) >= MAX_CALL_ATTEMPTS) {
            String reason = call.WDR_No_Retry__c ? call.WDR_Outcome__c : outcome;
            update new WDR_Phone_Call__c(Id = call.Id, WDR_Status__c = 'Needs Person', WDR_Outcome__c = clip(reason, 255));
            Task followUp = new Task(WhatId = call.WDR_Case__c, WhoId = call.WDR_Customer__c, Subject = 'Contact customer: phone assistant could not complete the call',
                Description = 'Case ' + call.WDR_Case__r.CaseNumber + ', call ' + call.Name + ' after ' + (call.WDR_Attempts__c ?? 0).intValue()
                    + ' attempt(s). ' + reason + '. Still needed: ' + remainingText(questionsOf(call)),
                Priority = 'High', Status = 'Not Started', ActivityDate = Date.today());
            if (String.valueOf(call.WDR_Case__r.OwnerId).startsWith('005')) {
                followUp.OwnerId = call.WDR_Case__r.OwnerId;
            }
            insert followUp;
            return 'Needs Person';
        }
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Status__c = 'Queued', WDR_Next_Attempt_At__c = System.now().addMinutes(RETRY_MINUTES),
            WDR_Outcome__c = clip(outcome, 255));
        return 'Queued';
    }

    // ------------------------------------------------------------------ a call ends

    /** What was saved at the end of a call. */
    public class FinishResult {
        public String status;
        public List<String> cases = new List<String>();
    }

    /** Saves the transcript and closes the call; an outgoing call with open questions is tried again later. */
    public static FinishResult finishCall(String callId, String transcript, Integer seconds, String outcome) {
        WDR_Phone_Call__c call = loadCall(callId);
        FinishResult result = new FinishResult();
        result.status = call.WDR_Status__c;
        if (call.WDR_Status__c != 'In Progress') {
            return result;
        }
        Boolean outgoing = call.WDR_Direction__c == 'Outbound';
        // every attempt is kept: a retried call adds its transcript after the earlier one
        String earlier = String.isBlank(call.WDR_Transcript__c) ? '' : call.WDR_Transcript__c + '\n\n--- next attempt ---\n';
        update new WDR_Phone_Call__c(Id = call.Id, WDR_Duration_Seconds__c = seconds, WDR_Ended_At__c = System.now(),
            WDR_Transcript__c = (earlier + (transcript ?? '')).right(131000), WDR_Outcome__c = clip(call.WDR_Outcome__c ?? outcome, 255),
            WDR_Status__c = outgoing ? 'In Progress' : 'Completed');
        result.cases = WDR_VoiceService.saveTranscript(call.WDR_Session_Key__c, transcript);
        result.status = 'Completed';
        if (outgoing && !result.cases.contains(call.WDR_Case__r.CaseNumber) && String.isNotBlank(transcript)) {
            insert new CaseComment(ParentId = call.WDR_Case__c, IsPublished = false,
                CommentBody = (WDR_VoiceService.BRAND + ' phone assistant called the customer, transcript (' + System.now().format('dd MMM yyyy', WDR_VoiceService.TIME_ZONE)
                    + '):\n' + transcript).left(3990));
            result.cases.add(call.WDR_Case__r.CaseNumber);
        }
        if (outgoing) {
            WDR_Phone_Call__c now = loadCall(call.Id);
            if (!now.WDR_No_Retry__c && String.isBlank(remainingText(questionsOf(now)))) {
                update new WDR_Phone_Call__c(Id = now.Id, WDR_Status__c = 'Completed');
            } else {
                result.status = retryOrHandOver(now, now.WDR_Identity_Confirmed__c ? 'Ended before every question was answered' : 'The customer was not reached');
            }
        }
        return result;
    }

    // ------------------------------------------------------------------ helpers

    private static WDR_Phone_Call__c loadCall(String callId) {
        Id key;
        try {
            key = Id.valueOf((callId ?? '').trim());
        } catch (StringException notAnId) {
            throw new PhoneException('Unknown call.');
        }
        List<WDR_Phone_Call__c> rows = [
            SELECT Id, Name, WDR_Direction__c, WDR_Status__c, WDR_Phone__c, WDR_Case__c, WDR_Customer__c, WDR_Verification__c, WDR_Session_Key__c,
                WDR_Exotel_Call_Sid__c, WDR_Identity_Confirmed__c, WDR_Questions__c, WDR_Attempts__c, WDR_No_Retry__c, WDR_Outcome__c, WDR_Transcript__c,
                WDR_Case__r.CaseNumber, WDR_Case__r.Subject, WDR_Case__r.Status, WDR_Case__r.IsClosed, WDR_Case__r.OwnerId, WDR_Case__r.Order__c,
                WDR_Case__r.Order_ID__c, WDR_Case__r.Product_Batch__c, WDR_Customer__r.Name, WDR_Customer__r.FirstName
            FROM WDR_Phone_Call__c WHERE Id = :key WITH SYSTEM_MODE
        ];
        if (rows.isEmpty()) {
            throw new PhoneException('Unknown call.');
        }
        return rows[0];
    }

    private static WDR_Phone_Call__c requireActive(String callId) {
        WDR_Phone_Call__c call = loadCall(callId);
        if (call.WDR_Status__c != 'In Progress') {
            throw new PhoneException('This call is not in progress.');
        }
        return call;
    }

    private static WDR_Phone_Call__c requireOutgoing(String callId, Boolean needsIdentity) {
        WDR_Phone_Call__c call = requireActive(callId);
        if (call.WDR_Direction__c != 'Outbound' || call.WDR_Case__c == null) {
            throw new PhoneException('This is not an outgoing call about a case.');
        }
        if (needsIdentity && !call.WDR_Identity_Confirmed__c) {
            throw new PhoneException('Confirm that you are speaking with the customer first.');
        }
        return call;
    }

    private static List<Contact> profilesOf(WDR_Phone_Call__c call) {
        if (call.WDR_Verification__c == null) {
            return new List<Contact>();
        }
        String ids = [SELECT WDR_Customer_Ids__c FROM WDR_Voice_Verification__c WHERE Id = :call.WDR_Verification__c WITH SYSTEM_MODE].WDR_Customer_Ids__c;
        List<String> keys = (ids ?? '').split(',');
        return [SELECT Id, Name, FirstName FROM Contact WHERE Id IN :keys WITH SYSTEM_MODE ORDER BY Name];
    }

    @TestVisible
    private static List<Question> questionsOf(WDR_Phone_Call__c call) {
        return String.isBlank(call.WDR_Questions__c)
            ? new List<Question>()
            : (List<Question>) JSON.deserialize(call.WDR_Questions__c, List<Question>.class);
    }

    private static Question questionFor(List<Question> questions, String key) {
        String wanted = (key ?? '').trim().toLowerCase();
        for (Question q : questions) {
            if (q.answer == null && q.key == wanted) {
                return q;
            }
        }
        return null;
    }

    private static String remainingText(List<Question> questions) {
        List<String> open = new List<String>();
        for (Question q : questions) {
            if (q.answer == null) {
                open.add(q.ask + ' (' + q.key + ')');
            }
        }
        return String.join(open, '; ');
    }

    private static String openKeys(List<Question> questions) {
        List<String> keys = new List<String>();
        for (Question q : questions) {
            if (q.answer == null) {
                keys.add(q.key);
            }
        }
        return keys.isEmpty() ? 'none, all are answered' : String.join(keys, ', ');
    }

    private static Order orderFor(Id customerId, String said) {
        String digits = digitsOnly(said);
        if (String.isBlank(digits)) {
            return null;
        }
        String orderNumber = digits.leftPad(8, '0');
        List<Order> own = [
            SELECT Id, OrderNumber FROM Order
            WHERE OrderNumber = :orderNumber AND (BillToContactId = :customerId OR ShipToContactId = :customerId) WITH SYSTEM_MODE LIMIT 1
        ];
        if (!own.isEmpty()) {
            return own[0];
        }
        // demo orders are often tied to the customer only through an earlier case
        List<Case> linked = [
            SELECT Order__c FROM Case
            WHERE ContactId = :customerId AND Order__r.OrderNumber = :orderNumber WITH SYSTEM_MODE LIMIT 1
        ];
        return linked.isEmpty() ? null : [SELECT Id, OrderNumber FROM Order WHERE Id = :linked[0].Order__c WITH SYSTEM_MODE];
    }

    private static List<Contact> customersForMobile(String digits) {
        List<Contact> found = new List<Contact>();
        String tail = '%' + digits.right(4);
        for (Contact customer : [
            SELECT Id, Name, FirstName, MobilePhone FROM Contact WHERE MobilePhone LIKE :tail WITH SYSTEM_MODE ORDER BY Name LIMIT 200
        ]) {
            if (lastTenDigits(customer.MobilePhone) == digits && found.size() < 6) {
                found.add(customer);
            }
        }
        return found;
    }

    /** A whole word of at least three letters from the profile name was said. */
    private static Boolean nameMatches(String name, String said) {
        List<String> words = said.split(' ');
        for (String part : (name ?? '').toLowerCase().split(' ')) {
            if (part.length() >= 3 && words.contains(part)) {
                return true;
            }
        }
        return false;
    }

    private static String firstName(Contact customer) {
        return String.isNotBlank(customer.FirstName) ? customer.FirstName : customer.Name.split(' ')[0];
    }

    /** Demo data carries another retailer's name in places. */
    private static String brandSafe(String text) {
        return text == null ? '' : text.replaceAll('(?i)decathlon', WDR_VoiceService.BRAND);
    }

    private static String clip(String value, Integer size) {
        return value == null ? null : value.left(size);
    }

    private static String digitsOnly(String value) {
        return value == null ? '' : value.replaceAll('[^0-9]', '');
    }

    private static String lastTenDigits(String value) {
        String digits = digitsOnly(value);
        return digits.length() < 10 ? null : digits.right(10);
    }
}
