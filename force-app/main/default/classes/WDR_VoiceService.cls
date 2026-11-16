/**
 * WD Retail voice concierge: everything the public voice assistant may read or do for a caller.
 *
 * Identity: the caller says the mobile registered on their customer profile (Contact.MobilePhone), an OTP is issued
 * (demo: shown on the portal's phone panel, never sent), and only after the right OTP does any customer data flow.
 * One mobile can hold several profiles (a family number); the caller then picks one by name.
 *
 * Every fact returned here comes from the org's own records (Contact, Order, OrderItem, Case, CaseHistory,
 * EmailMessage, ReturnOrder, Product_Batch__c). Nothing is estimated: when a field is empty the message says so, and
 * the agent is told not to fill the gap.
 *
 * Runs without sharing because the caller is an anonymous customer, not a Salesforce user; authorisation is the OTP
 * verification. Every customer-data method takes the verification Id and the chosen profile Id from the agent's own
 * variables (never from the conversation) and re-checks here that the verification is valid and the profile is one
 * registered to the verified mobile.
 *
 * Each action also writes WDR_Voice_Event__c rows ("cards") keyed by the gateway's session key. The voice gateway
 * polls them and the portal renders them next to the conversation.
 */
public without sharing class WDR_VoiceService {
    public static final Integer OTP_MINUTES = 5;
    public static final Integer MAX_ATTEMPTS = 3;
    public static final Integer SESSION_HOURS = 2;
    public static final String BRAND = 'WD Retail';
    public static final String SMS_SENDER = 'WDRETL';
    public static final String TIME_ZONE = 'Asia/Kolkata';
    /** Demo: the OTP is stored and shown on the portal's demo phone, never sent as an SMS. */
    public static final Boolean MOCK_MODE = true;
    /** Return window of the standard return policy, counted from the order date on record. */
    public static final Integer RETURN_WINDOW_DAYS = 30;
    public static final String CASE_RECORD_TYPE = 'FMCG_Case';
    public static final String CASE_ORIGIN = 'Voice';
    /** Case.Escalation_Reason__c is a 100-character text field. */
    private static final Integer ESCALATION_REASON_MAX = 100;

    /** A caller-facing failure: the message is safe for the agent to act on. */
    public class VoiceException extends Exception {}

    // ------------------------------------------------------------------ categories

    /** One kind of request the caller can log by voice, mapped to the org's FMCG case classification. */
    public class Category {
        public String key;
        public String category;
        public String subCategory;
        public String caseType;
        public String spoken;
        public String priority;
        Category(String key, String category, String subCategory, String caseType, String spoken, String priority) {
            this.key = key;
            this.category = category;
            this.subCategory = subCategory;
            this.caseType = caseType;
            this.spoken = spoken;
            this.priority = priority;
        }
    }

    /**
     * Voice request keys → Case_Category__c / Sub_Category__c / Case_Type__c (valid pairs of the FMCG Case record
     * type). Keep this list and the agent's create_case category description identical.
     */
    public static final List<Category> CATEGORIES = new List<Category>{
        new Category('order_not_delivered', 'Order & Delivery', 'Order Not Delivered', 'Complaint', 'order not delivered', 'Medium'),
        new Category('wrong_item', 'Order & Delivery', 'Wrong Product Delivered', 'Complaint', 'wrong product delivered', 'Medium'),
        new Category('delivery_reschedule', 'Order & Delivery', 'Delivery Rescheduled', 'Request', 'delivery reschedule request', 'Low'),
        new Category('cancel_order', 'Order & Delivery', null, 'Request', 'order cancellation request', 'Medium'),
        new Category('damaged_or_defective', 'Product Issue', 'Quality Issue', 'Complaint', 'damaged or defective product', 'High'),
        new Category('missing_items', 'Product Issue', 'Missing Items', 'Complaint', 'missing items in the order', 'Medium'),
        new Category('packaging_defect', 'Product Issue', 'Packaging Defect', 'Complaint', 'packaging defect', 'Medium'),
        new Category('return_request', 'Returns & Refunds', 'Return Request', 'Request', 'return request', 'Medium'),
        new Category('replacement_request', 'Returns & Refunds', 'Replacement Request', 'Request', 'replacement request', 'Medium'),
        new Category('refund_status', 'Returns & Refunds', 'Refund Status', 'Inquiry', 'refund status query', 'Medium'),
        new Category('payment_or_billing', 'Billing & Payments', 'Incorrect Billing', 'Complaint', 'payment or billing issue', 'Medium'),
        new Category('offer_or_coupon', 'Promotion & Offers', 'Offer Not Applied', 'Complaint', 'offer or coupon not applied', 'Low'),
        new Category('service_complaint', 'Complaint / Feedback', 'Service Complaint', 'Complaint', 'service complaint', 'Medium'),
        new Category('product_safety', 'Product Issue', 'Quality Issue', 'Escalation', 'product safety concern', 'Critical'),
        new Category('other', 'General Inquiry', 'Product Information', 'Inquiry', 'general request', 'Low')
    };

    // ------------------------------------------------------------------ verification

    /** Result of sending the OTP. */
    public class OtpResult {
        public Boolean sent = false;
        public Id verificationId;
        public String maskedMobile;
        public String message;
    }

    /**
     * Finds the customer profiles registered to the mobile and issues an OTP (demo: shown on the portal phone panel).
     * @param mobile the number the caller said
     * @param sessionKey the voice gateway session (cards go there)
     * @return whether an OTP was issued
     */
    public static OtpResult sendOtp(String mobile, String sessionKey) {
        OtpResult result = new OtpResult();
        String digits = lastTenDigits(mobile);
        if (digits == null) {
            result.message = 'That does not sound like a 10 digit mobile number. Ask the caller to say it again, digit by digit.';
            return result;
        }
        result.maskedMobile = 'ending ' + digits.right(4);
        List<Contact> customers = customersForMobile(digits);
        if (customers.isEmpty()) {
            emit(sessionKey, 'notice', new Map<String, Object>{
                'tone' => 'warn', 'title' => 'Mobile not registered', 'text' => 'No ' + BRAND + ' profile uses the mobile ' + result.maskedMobile + '.'
            }, null);
            result.message = 'No ' + BRAND + ' profile is registered to the mobile ' + result.maskedMobile
                + '. Ask the caller to check the number, or to use the mobile registered with ' + BRAND + '.';
            return result;
        }
        String otp = String.valueOf(Math.abs(Crypto.getRandomInteger())).leftPad(6, '0').right(6);
        List<String> ids = new List<String>();
        for (Contact customer : customers) {
            ids.add(customer.Id);
        }
        WDR_Voice_Verification__c verification = new WDR_Voice_Verification__c(
            WDR_Mobile__c = digits,
            WDR_OTP__c = otp,
            WDR_OTP_Expires_At__c = System.now().addMinutes(OTP_MINUTES),
            WDR_Attempts__c = 0,
            WDR_Verified__c = false,
            WDR_Customer_Ids__c = String.join(ids, ','),
            WDR_Session_Key__c = clip(sessionKey, 64)
        );
        insert verification;
        String sms = otp + ' is your OTP to verify your ' + BRAND + ' profile on the voice assistant. Valid for '
            + OTP_MINUTES + ' minutes. Do not share it with anyone.';
        if (MOCK_MODE) {
            emit(sessionKey, 'sms', new Map<String, Object>{ 'from' => SMS_SENDER, 'text' => sms, 'otp' => otp }, null);
        }
        // Production: send the SMS through the client's provider here (Named Credential, Queueable) and hash the OTP.
        emit(sessionKey, 'otp_sent', new Map<String, Object>{ 'maskedMobile' => result.maskedMobile, 'minutes' => OTP_MINUTES }, null);
        result.sent = true;
        result.verificationId = verification.Id;
        result.message = 'A 6 digit OTP was sent to the mobile ' + result.maskedMobile + '. Ask the caller to read it out.';
        return result;
    }

    /** Result of checking the OTP. */
    public class VerifyResult {
        public Boolean verified = false;
        public Boolean locked = false;
        public Integer attemptsLeft = 0;
        public Integer profileCount = 0;
        public Id customerId;
        public String customerName;
        public String profileChoices;
        public String message;
    }

    /**
     * @param verificationId the verification the agent holds
     * @param otp what the caller said
     * @param sessionKey gateway session
     * @return whether the caller is verified, and the profile (when only one) or the choices
     */
    public static VerifyResult verifyOtp(String verificationId, String otp, String sessionKey) {
        VerifyResult result = new VerifyResult();
        WDR_Voice_Verification__c verification = loadVerification(verificationId);
        if (verification == null) {
            result.message = 'No OTP was sent in this conversation. Ask for the registered mobile number first.';
            return result;
        }
        Integer attempts = (verification.WDR_Attempts__c ?? 0).intValue();
        if (verification.WDR_Verified__c) {
            return verifiedResult(verification, sessionKey);
        }
        if (attempts >= MAX_ATTEMPTS) {
            result.locked = true;
            result.message = 'Too many wrong OTPs. Verification is locked for this call; the caller can try again later.';
            return result;
        }
        if (verification.WDR_OTP_Expires_At__c < System.now()) {
            result.attemptsLeft = MAX_ATTEMPTS - attempts;
            result.message = 'The OTP has expired. Offer to send a new one to the same mobile.';
            return result;
        }
        if (digitsOnly(otp) != verification.WDR_OTP__c) {
            attempts++;
            update new WDR_Voice_Verification__c(Id = verification.Id, WDR_Attempts__c = attempts);
            result.attemptsLeft = Math.max(0, MAX_ATTEMPTS - attempts);
            result.locked = result.attemptsLeft == 0;
            emit(sessionKey, 'notice', new Map<String, Object>{
                'tone' => 'warn', 'title' => result.locked ? 'Verification locked' : 'OTP did not match',
                'text' => result.locked ? 'Too many wrong attempts for this call.' : result.attemptsLeft + ' attempt(s) left.'
            }, null);
            result.message = result.locked
                ? 'That OTP is wrong and verification is now locked for this call.'
                : 'That OTP does not match. ' + result.attemptsLeft + ' attempt' + (result.attemptsLeft == 1 ? '' : 's') + ' left. Ask the caller to read it again.';
            return result;
        }
        verification.WDR_Verified__c = true;
        verification.WDR_Verified_At__c = System.now();
        if (String.isNotBlank(sessionKey)) {
            verification.WDR_Session_Key__c = clip(sessionKey, 64);
        }
        List<String> ids = verification.WDR_Customer_Ids__c.split(',');
        if (ids.size() == 1) {
            verification.WDR_Selected_Customer__c = ids[0];
        }
        update verification;
        return verifiedResult(verification, sessionKey);
    }

    private static VerifyResult verifiedResult(WDR_Voice_Verification__c verification, String sessionKey) {
        VerifyResult result = new VerifyResult();
        result.verified = true;
        result.attemptsLeft = MAX_ATTEMPTS - (verification.WDR_Attempts__c ?? 0).intValue();
        List<Contact> customers = registeredCustomers(verification);
        result.profileCount = customers.size();
        if (verification.WDR_Selected_Customer__c != null) {
            Contact chosen = null;
            for (Contact customer : customers) {
                if (customer.Id == verification.WDR_Selected_Customer__c) {
                    chosen = customer;
                }
            }
            result.customerId = verification.WDR_Selected_Customer__c;
            result.customerName = chosen?.Name;
            emit(sessionKey, 'verified', new Map<String, Object>{
                'name' => chosen?.Name, 'firstName' => firstName(chosen), 'maskedMobile' => 'ending ' + verification.WDR_Mobile__c.right(4)
            }, null);
            result.message = 'Verified. The caller is ' + result.customerName + '. Greet them by first name and go straight on with '
                + 'what they asked before verification; ask how you can help only if they had not asked anything yet.';
        } else {
            result.profileChoices = describeChoices(customers);
            List<Object> names = new List<Object>();
            for (Contact customer : customers) {
                names.add(customer.Name);
            }
            emit(sessionKey, 'profiles', new Map<String, Object>{
                'maskedMobile' => 'ending ' + verification.WDR_Mobile__c.right(4), 'names' => names
            }, null);
            result.message = 'Verified. This mobile has ' + customers.size() + ' customer profiles: ' + result.profileChoices
                + '. Ask whose profile the caller wants to talk about.';
        }
        return result;
    }

    /** Result of choosing a profile. */
    public class SelectResult {
        public Boolean selected = false;
        public Id customerId;
        public String customerName;
        public String message;
    }

    /**
     * @param verificationId the verified verification
     * @param nameHint the name the caller said
     * @param sessionKey gateway session
     * @return the chosen profile, or the choices when the hint matches none or several
     */
    public static SelectResult selectProfile(String verificationId, String nameHint, String sessionKey) {
        SelectResult result = new SelectResult();
        WDR_Voice_Verification__c verification = requireVerified(verificationId);
        List<Contact> customers = registeredCustomers(verification);
        String hintText = (nameHint ?? '').toLowerCase().replaceAll('[^a-z0-9 ]', ' ').normalizeSpace();
        List<Contact> matches = new List<Contact>();
        for (Contact customer : customers) {
            if (String.isNotBlank(hintText) && nameMatches(customer.Name, hintText)) {
                matches.add(customer);
            }
        }
        if (matches.size() != 1) {
            result.message = 'Could not tell which profile. The profiles on this mobile are: ' + describeChoices(customers)
                + '. Ask the caller to say the name on the profile.';
            return result;
        }
        update new WDR_Voice_Verification__c(Id = verification.Id, WDR_Selected_Customer__c = matches[0].Id);
        result.selected = true;
        result.customerId = matches[0].Id;
        result.customerName = matches[0].Name;
        emit(sessionKey, 'verified', new Map<String, Object>{
            'name' => matches[0].Name, 'firstName' => firstName(matches[0]), 'maskedMobile' => 'ending ' + verification.WDR_Mobile__c.right(4)
        }, null);
        result.message = 'Now talking about the profile of ' + matches[0].Name + '. Greet them by first name and go straight on with what the caller asked.';
        return result;
    }

    // ------------------------------------------------------------------ profile

    /**
     * The customer at a glance: profile, orders and requests. Short spoken facts; identifiers masked.
     * @return facts to answer from
     */
    public static String profileSummary(String verificationId, String customerId, String sessionKey) {
        Contact customer = requireCustomer(verificationId, customerId);
        List<Order> orders = ordersFor(customer, null, 10);
        Integer openCases = [SELECT COUNT() FROM Case WHERE ContactId = :customer.Id AND IsClosed = false WITH SYSTEM_MODE];
        Integer allCases = [SELECT COUNT() FROM Case WHERE ContactId = :customer.Id WITH SYSTEM_MODE];
        List<String> facts = new List<String>();
        facts.add('Customer: ' + customer.Name + (customer.MailingCity == null ? '' : ', ' + customer.MailingCity) + '.');
        facts.add('With ' + BRAND + ' since ' + month(customer.CreatedDate) + '.');
        facts.add('Registered email: ' + maskEmail(customer.Email) + '.');
        facts.add('Orders on record: ' + orders.size() + (orders.isEmpty() ? '.' : '; latest is order ' + orders[0].OrderNumber
            + ' of ' + day(orders[0].EffectiveDate) + ', ' + orderStatusWords(orders[0].Status) + ', ' + rupees(orders[0].TotalAmount) + '.'));
        facts.add('Service requests: ' + openCases + ' open, ' + allCases + ' in total.');
        emit(sessionKey, 'profile', new Map<String, Object>{
            'name' => customer.Name,
            'city' => customer.MailingCity,
            'since' => month(customer.CreatedDate),
            'email' => maskEmail(customer.Email),
            'mobile' => 'ending ' + lastFour(customer.MobilePhone),
            'orders' => orders.size(),
            'openCases' => openCases,
            'totalCases' => allCases,
            'lastOrder' => orders.isEmpty() ? null : orderMap(orders[0], false)
        }, null);
        return String.join(facts, ' ');
    }

    // ------------------------------------------------------------------ orders

    /** Result of reading orders. */
    public class OrdersResult {
        public Integer orderCount = 0;
        public String summary;
        public String message;
    }

    /**
     * Without an order number: the recent orders (number, date, status, amount). With one: that order in full,
     * including items, linked service requests and any return record.
     */
    public static OrdersResult orders(String verificationId, String customerId, String orderNumber, String sessionKey) {
        Contact customer = requireCustomer(verificationId, customerId);
        OrdersResult result = new OrdersResult();
        String wanted = normaliseOrderNumber(orderNumber);
        if (String.isNotBlank(wanted)) {
            List<Order> one = ordersFor(customer, wanted, 1);
            if (one.isEmpty()) {
                result.message = 'Order ' + wanted + ' is not on this customer\'s profile. Read the recent orders and ask which one.';
                return result;
            }
            result.orderCount = 1;
            result.summary = describeOrder(customer, one[0], sessionKey);
            result.message = 'Give the order status and what was in it in one or two sentences. Mention a linked request only if relevant.';
            return result;
        }
        List<Order> recent = ordersFor(customer, null, 5);
        result.orderCount = recent.size();
        if (recent.isEmpty()) {
            result.summary = 'There are no orders on this customer profile.';
            result.message = 'Say so plainly.';
            return result;
        }
        List<String> lines = new List<String>();
        List<Object> cards = new List<Object>();
        for (Order o : recent) {
            lines.add('order ' + o.OrderNumber + ' of ' + day(o.EffectiveDate) + ', ' + orderStatusWords(o.Status) + ', ' + rupees(o.TotalAmount)
                + ', ' + itemSummary(o));
            cards.add(orderMap(o, false));
        }
        emit(sessionKey, 'orders', new Map<String, Object>{ 'items' => cards }, null);
        if (recent.size() == 1) {
            result.summary = describeOrder(customer, recent[0], sessionKey);
            result.message = 'Only one order: give its status directly.';
        } else {
            result.summary = recent.size() + ' recent orders: ' + String.join(lines, '; ') + '.';
            result.message = 'Several orders. Say how many, read only the order dates and main items briefly, and ask which one the caller means. '
                + 'When they pick one, call get_orders again with that order number.';
        }
        return result;
    }

    private static String describeOrder(Contact customer, Order o, String sessionKey) {
        List<Case> linked = [
            SELECT CaseNumber, Subject, Status, IsClosed, Sub_Category__c
            FROM Case WHERE ContactId = :customer.Id AND Order__c = :o.Id WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 5
        ];
        List<ReturnOrder> returns = [SELECT ReturnOrderNumber, Status, CreatedDate FROM ReturnOrder WHERE OrderId = :o.Id WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 3];
        Map<String, Object> card = orderMap(o, true);
        List<Object> caseRows = new List<Object>();
        List<String> caseText = new List<String>();
        for (Case c : linked) {
            caseRows.add(new Map<String, Object>{ 'number' => c.CaseNumber, 'subject' => brandSafe(c.Subject), 'status' => statusWords(c.Status, c.IsClosed) });
            caseText.add('case ' + c.CaseNumber + ' (' + statusWords(c.Status, c.IsClosed) + ')');
        }
        List<Object> returnRows = new List<Object>();
        List<String> returnText = new List<String>();
        for (ReturnOrder r : returns) {
            returnRows.add(new Map<String, Object>{ 'number' => r.ReturnOrderNumber, 'status' => r.Status, 'date' => day(r.CreatedDate) });
            returnText.add('return ' + r.ReturnOrderNumber + ' is ' + (r.Status ?? 'recorded').toLowerCase());
        }
        card.put('cases', caseRows);
        card.put('returns', returnRows);
        emit(sessionKey, 'order', card, null);
        return 'Order ' + o.OrderNumber + ', placed on ' + day(o.EffectiveDate) + ', status: ' + orderStatusWords(o.Status) + ', total ' + rupees(o.TotalAmount)
            + '. Items: ' + itemSummary(o) + '.'
            + (caseText.isEmpty() ? ' No service request is linked to this order.' : ' Linked service requests: ' + String.join(caseText, ', ') + '.')
            + (returnText.isEmpty() ? '' : ' Return records: ' + String.join(returnText, ', ') + '.')
            + ' No delivery date or tracking number is recorded on the order; do not guess one.';
    }

    /** Result of checking what the caller may do with an order. */
    public class OptionsResult {
        public Boolean eligible = false;
        public String summary;
        public String message;
    }

    /**
     * Whether an order can be cancelled, returned or exchanged, decided from the order's status and date on record
     * and the open requests already raised for it. Demo rules: cancel while not delivered; return or exchange within
     * RETURN_WINDOW_DAYS of the order date once delivered.
     * @param intent cancel, return or exchange
     */
    public static OptionsResult orderOptions(String verificationId, String customerId, String orderNumber, String intent, String sessionKey) {
        Contact customer = requireCustomer(verificationId, customerId);
        OptionsResult result = new OptionsResult();
        String wanted = normaliseOrderNumber(orderNumber);
        String what = (intent ?? '').trim().toLowerCase();
        if (!new Set<String>{ 'cancel', 'return', 'exchange' }.contains(what)) {
            what = 'return';
        }
        List<Order> found = String.isBlank(wanted) ? new List<Order>() : ordersFor(customer, wanted, 1);
        if (found.isEmpty()) {
            result.message = String.isBlank(wanted)
                ? 'Ask which order the caller means; call get_orders to list the recent ones.'
                : 'Order ' + wanted + ' is not on this customer\'s profile. Ask the caller to check the order number.';
            return result;
        }
        Order o = found[0];
        Boolean delivered = o.Status == 'Delivered';
        Integer age = o.EffectiveDate == null ? null : o.EffectiveDate.daysBetween(today());
        String reason;
        if (what == 'cancel') {
            result.eligible = !delivered;
            reason = delivered
                ? 'Order ' + o.OrderNumber + ' is already delivered, so it cannot be cancelled. A return can be checked instead.'
                : 'Order ' + o.OrderNumber + ' is ' + orderStatusWords(o.Status) + ', so a cancellation can be requested.';
        } else if (!delivered) {
            reason = 'Order ' + o.OrderNumber + ' is ' + orderStatusWords(o.Status) + '. A ' + what
                + ' only applies after delivery, so the caller can ask to cancel it instead.';
        } else if (age == null) {
            reason = 'The order date is missing on order ' + o.OrderNumber + ', so the ' + what + ' window cannot be checked; offer to log a request for the team to review.';
        } else {
            result.eligible = age <= RETURN_WINDOW_DAYS;
            reason = 'Order ' + o.OrderNumber + ' was placed on ' + day(o.EffectiveDate) + ', ' + age + ' days ago. The ' + what + ' window is '
                + RETURN_WINDOW_DAYS + ' days, so it is ' + (result.eligible ? 'within' : 'outside') + ' the window.';
        }
        Set<String> sameKind = what == 'cancel' ? new Set<String>() : new Set<String>{ 'Return Request', 'Replacement Request' };
        List<Case> existing = [
            SELECT CaseNumber, Status, IsClosed, Sub_Category__c, Subject FROM Case
            WHERE ContactId = :customer.Id AND Order__c = :o.Id AND IsClosed = false WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 5
        ];
        List<Object> existingRows = new List<Object>();
        List<String> existingText = new List<String>();
        for (Case c : existing) {
            Boolean related = what == 'cancel'
                ? (c.Subject ?? '').toLowerCase().contains('cancel')
                : sameKind.contains(c.Sub_Category__c) || (c.Subject ?? '').toLowerCase().contains(what);
            if (related) {
                existingRows.add(new Map<String, Object>{ 'number' => c.CaseNumber, 'status' => statusWords(c.Status, c.IsClosed), 'subject' => brandSafe(c.Subject) });
                existingText.add('case ' + c.CaseNumber + ' is already open for this (' + statusWords(c.Status, c.IsClosed) + ')');
            }
        }
        emit(sessionKey, 'eligibility', new Map<String, Object>{
            'order' => o.OrderNumber, 'intent' => what, 'eligible' => result.eligible, 'reason' => reason,
            'status' => orderStatusWords(o.Status), 'orderDate' => day(o.EffectiveDate), 'existing' => existingRows,
            'policy' => what == 'cancel' ? 'Cancellation possible until delivery' : RETURN_WINDOW_DAYS + '-day ' + what + ' window from the order date'
        }, null);
        result.summary = reason + (existingText.isEmpty() ? '' : ' Note: ' + String.join(existingText, '; ') + '.');
        result.message = !existingText.isEmpty()
            ? 'Tell the caller a request is already open for this and give its status; do not log a duplicate unless they insist.'
            : result.eligible
                ? 'Tell the caller it is possible, say in one sentence what you will log, and ask for a yes before calling create_case with category '
                    + (what == 'cancel' ? 'cancel_order' : what == 'exchange' ? 'replacement_request' : 'return_request') + ' and this order number.'
                : 'Explain why in one sentence, without inventing exceptions. Offer the alternative mentioned, or to log a request for the team to review.';
        return result;
    }

    // ------------------------------------------------------------------ cases

    /** Result of reading cases. */
    public class CasesResult {
        public Integer caseCount = 0;
        public String summary;
        public String message;
    }

    /**
     * Without a case number: one case in full, or several by short subject so the agent asks which one. With a
     * case number: that case in full, with its history and the latest update the customer was sent.
     */
    public static CasesResult cases(String verificationId, String customerId, String caseNumber, String sessionKey) {
        Contact customer = requireCustomer(verificationId, customerId);
        CasesResult result = new CasesResult();
        String wanted = normaliseCaseNumber(caseNumber);
        if (String.isNotBlank(wanted)) {
            List<Case> one = caseQuery(customer.Id, wanted, false, 1);
            if (one.isEmpty()) {
                result.message = 'There is no case number ' + wanted + ' on this profile. List the recent requests and ask which one.';
                return result;
            }
            result.caseCount = 1;
            result.summary = describeCase(one[0], sessionKey);
            result.message = caseGuidance(one[0]);
            return result;
        }
        List<Case> open = caseQuery(customer.Id, null, true, 5);
        List<Case> recent = open.isEmpty() ? caseQuery(customer.Id, null, false, 5) : open;
        result.caseCount = recent.size();
        if (recent.isEmpty()) {
            result.summary = 'There are no service requests on this profile.';
            result.message = 'Say so and offer to log a new request.';
            return result;
        }
        List<Object> rows = new List<Object>();
        List<String> lines = new List<String>();
        Integer index = 0;
        for (Case c : recent) {
            index++;
            rows.add(caseRow(c));
            lines.add(index + ') case ' + c.CaseNumber + ': ' + shortSubject(c.Subject) + ', raised ' + day(c.CreatedDate) + (c.IsClosed ? ' (closed)' : ''));
        }
        emit(sessionKey, 'cases', new Map<String, Object>{ 'items' => rows, 'scope' => open.isEmpty() ? 'recent' : 'open' }, null);
        if (recent.size() == 1) {
            result.summary = describeCase(recent[0], sessionKey);
            result.message = 'Only one request: ' + caseGuidance(recent[0]);
        } else {
            result.summary = (open.isEmpty() ? 'No open requests. The most recent ' : recent.size() + ' open ') + 'requests: ' + String.join(lines, '; ') + '.';
            result.message = 'Several requests. Do not give their details yet: say how many there are, read only the short subjects, '
                + 'and ask which one the caller wants to know about. When they pick one (by subject, number or position), '
                + 'call get_cases again with that case number.';
        }
        return result;
    }

    private static String caseGuidance(Case c) {
        if (c.Status == 'Waiting on Customer') {
            return 'The team is waiting for the caller. Say what the latest update asked for (only if it is in the facts) and offer to add '
                + 'their answer to the case now with update_case action add_info.';
        }
        if (c.IsClosed) {
            return 'Give the closing facts in one or two sentences. If the issue is not solved, offer to log a new request.';
        }
        return 'Give the status and the latest update in one or two sentences. Only mention a date that appears in the facts. '
            + 'If the caller is unhappy with progress, offer to escalate it or to arrange a call back.';
    }

    private static String describeCase(Case c, String sessionKey) {
        List<EmailMessage> emails = [
            SELECT Subject, TextBody, Incoming, MessageDate FROM EmailMessage WHERE ParentId = :c.Id WITH SYSTEM_MODE ORDER BY MessageDate DESC LIMIT 6
        ];
        List<CaseComment> comments = [
            SELECT CommentBody, CreatedDate FROM CaseComment WHERE ParentId = :c.Id WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 4
        ];
        List<CaseHistory> history = [
            SELECT Field, OldValue, NewValue, CreatedDate FROM CaseHistory WHERE CaseId = :c.Id AND Field = 'Status' WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 6
        ];
        List<CaseMilestone> milestones = [
            SELECT TargetDate, MilestoneType.Name FROM CaseMilestone WHERE CaseId = :c.Id AND IsCompleted = false WITH SYSTEM_MODE ORDER BY TargetDate LIMIT 1
        ];
        EmailMessage lastToCustomer = null;
        for (EmailMessage email : emails) {
            if (!email.Incoming && lastToCustomer == null) {
                lastToCustomer = email;
            }
        }
        // timeline: newest first, from the case's own records
        List<Map<String, Object>> timeline = new List<Map<String, Object>>();
        for (CaseHistory change : history) {
            timeline.add(new Map<String, Object>{ 'at' => change.CreatedDate, 'kind' => 'status',
                'label' => 'Status changed to ' + statusWords(String.valueOf(change.NewValue), String.valueOf(change.NewValue) == 'Closed') });
        }
        for (EmailMessage email : emails) {
            timeline.add(new Map<String, Object>{ 'at' => email.MessageDate, 'kind' => email.Incoming ? 'in' : 'out',
                'label' => (email.Incoming ? 'You wrote: ' : BRAND + ' replied: ') + shortSubject(brandSafe(email.Subject)) });
        }
        for (CaseComment comment : comments) {
            timeline.add(new Map<String, Object>{ 'at' => comment.CreatedDate, 'kind' => 'note', 'label' => 'Update added: ' + shortSubject(plain(comment.CommentBody)) });
        }
        timeline.add(new Map<String, Object>{ 'at' => c.CreatedDate, 'kind' => 'created', 'label' => 'Request raised' + (c.Origin == null ? '' : ' by ' + c.Origin.toLowerCase()) });
        List<Object> sortedTimeline = sortTimeline(timeline);

        String latestUpdate = lastToCustomer == null ? null : brandSafe(latestReply(lastToCustomer.TextBody)).left(400);
        Map<String, Object> card = caseRow(c);
        card.put('subCategory', c.Sub_Category__c);
        card.put('priority', c.Priority);
        card.put('updated', day(c.LastModifiedDate));
        card.put('order', c.Order__r?.OrderNumber);
        card.put('orderStatus', c.Order__r == null ? null : orderStatusWords(c.Order__r.Status));
        card.put('escalation', c.Escalation_Reason__c);
        card.put('target', milestones.isEmpty() ? null : day(milestones[0].TargetDate));
        card.put('latestUpdate', latestUpdate == null ? null : new Map<String, Object>{ 'date' => day(lastToCustomer.MessageDate), 'text' => latestUpdate });
        card.put('timeline', sortedTimeline);
        card.put('feedback', c.CSAT__c);
        emit(sessionKey, 'case', card, c.Id);

        List<String> facts = new List<String>();
        facts.add('Case ' + c.CaseNumber + ': ' + brandSafe(c.Subject) + '.');
        facts.add('Category: ' + (c.Case_Category__c ?? 'not classified') + (c.Sub_Category__c == null ? '' : ', ' + c.Sub_Category__c) + '.');
        facts.add('Raised on ' + day(c.CreatedDate) + ', last updated ' + day(c.LastModifiedDate) + '.');
        facts.add('Status: ' + statusWords(c.Status, c.IsClosed) + '. Priority: ' + (c.Priority ?? 'not set') + '.');
        if (c.Order__r != null) {
            facts.add('Linked order ' + c.Order__r.OrderNumber + ', which is ' + orderStatusWords(c.Order__r.Status) + '.');
        } else if (String.isNotBlank(c.Order_ID__c)) {
            facts.add('Order mentioned on the case: ' + c.Order_ID__c + '.');
        }
        if (String.isNotBlank(c.Escalation_Reason__c)) {
            facts.add('Escalation reason on record: ' + c.Escalation_Reason__c + '.');
        }
        facts.add(milestones.isEmpty()
            ? 'No target resolution date is recorded on this case; do not give one.'
            : 'Target date on record: ' + day(milestones[0].TargetDate) + '.');
        facts.add(latestUpdate == null
            ? 'No written update has been sent to the customer on this case yet.'
            : 'Latest update ' + BRAND + ' sent the customer, on ' + day(lastToCustomer.MessageDate) + ': "' + latestUpdate + '"');
        if (c.IsClosed && String.isNotBlank(c.SDO_Service_Resolution__c)) {
            facts.add('Resolution on record: ' + brandSafe(plain(c.SDO_Service_Resolution__c)).left(300) + '.');
        }
        return String.join(facts, ' ');
    }

    /** Result of logging a case. */
    public class CaseResult {
        public Boolean created = false;
        public Boolean duplicate = false;
        public String caseNumber;
        public String message;
    }

    /**
     * Logs a request for the verified customer on the FMCG Case record type. Refuses a duplicate (same order and
     * category still open) unless the caller insisted.
     */
    public static CaseResult createCase(String verificationId, String customerId, String categoryKey, String summary, String details,
            String orderNumber, String batchCode, String sentiment, Boolean allowDuplicate, String sessionKey) {
        Contact customer = requireCustomer(verificationId, customerId);
        CaseResult result = new CaseResult();
        Category category = categoryOf(categoryKey);
        if (category == null) {
            result.message = 'Unknown category. Choose one of: ' + categoryKeys() + '.';
            return result;
        }
        Order linkedOrder = null;
        String wantedOrder = normaliseOrderNumber(orderNumber);
        if (String.isNotBlank(wantedOrder)) {
            List<Order> found = ordersFor(customer, wantedOrder, 1);
            if (found.isEmpty()) {
                result.message = 'Order ' + wantedOrder + ' is not on this customer\'s profile. Ask the caller to check the order number, or log without it.';
                return result;
            }
            linkedOrder = found[0];
        }
        if (linkedOrder != null && allowDuplicate != true) {
            // same request = same category and sub-category on the same order; a kind without a sub-category
            // (cancellation) only matches an open case whose subject names it, never any case in the category
            List<Case> same = new List<Case>();
            String marker = category.key == 'cancel_order' ? 'cancel' : null;
            for (Case open : [
                SELECT CaseNumber, Status, IsClosed, Subject, Case_Category__c, Sub_Category__c FROM Case
                WHERE ContactId = :customer.Id AND Order__c = :linkedOrder.Id AND IsClosed = false
                WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 20
            ]) {
                Boolean match = category.subCategory != null
                    ? open.Case_Category__c == category.category && open.Sub_Category__c == category.subCategory
                    : marker != null && (open.Subject ?? '').toLowerCase().contains(marker);
                if (match && same.isEmpty()) {
                    same.add(open);
                }
            }
            if (!same.isEmpty()) {
                result.duplicate = true;
                result.caseNumber = same[0].CaseNumber;
                emit(sessionKey, 'notice', new Map<String, Object>{
                    'tone' => 'info', 'title' => 'Already open', 'text' => 'Case ' + same[0].CaseNumber + ' already covers this for order ' + linkedOrder.OrderNumber + '.'
                }, null);
                result.message = 'Case ' + same[0].CaseNumber + ' is already open for this on order ' + linkedOrder.OrderNumber + ' (' + statusWords(same[0].Status, false)
                    + '). Tell the caller and offer its status instead. Log a new one only if they insist (allowDuplicate true).';
                return result;
            }
        }
        Product_Batch__c batch = null;
        if (String.isNotBlank(batchCode)) {
            String code = batchCode.toUpperCase().replaceAll('[^A-Z0-9]', '');
            List<Product_Batch__c> batches = [SELECT Id, Batch_Code__c FROM Product_Batch__c WHERE Batch_Code__c = :code WITH SYSTEM_MODE LIMIT 1];
            batch = batches.isEmpty() ? null : batches[0];
        }
        Case newCase = buildCase(customer, category, summary, details, linkedOrder, batch, sentiment);
        insert newCase;
        Case saved = caseQueryById(newCase.Id);
        result.created = true;
        result.caseNumber = saved.CaseNumber;
        Map<String, Object> card = caseRow(saved);
        card.put('subCategory', saved.Sub_Category__c);
        card.put('priority', saved.Priority);
        card.put('order', linkedOrder?.OrderNumber);
        card.put('batch', batch?.Batch_Code__c);
        card.put('batchSaid', batch == null && String.isNotBlank(batchCode) ? batchCode : null);
        card.put('safety', category.key == 'product_safety');
        emit(sessionKey, 'case_created', card, saved.Id);
        result.message = 'Logged request ' + saved.CaseNumber + ' for ' + category.spoken
            + (linkedOrder == null ? '' : ' on order ' + linkedOrder.OrderNumber) + '. Status: ' + statusWords(saved.Status, false) + '.'
            + (String.isNotBlank(batchCode) && batch == null ? ' The batch code ' + batchCode + ' was not found in our batch list, so it is noted in the description only.' : '')
            + (batch != null ? ' Linked to product batch ' + batch.Batch_Code__c + '.' : '')
            + ' Read out the case number digit by digit. No resolution date is set yet; do not promise one.'
            + (category.key == 'damaged_or_defective' || category.key == 'packaging_defect' || category.key == 'wrong_item'
                ? ' Suggest the caller adds a photo with the Add photo button on screen.' : '');
        return result;
    }

    /**
     * Builds (does not insert) the case, so a dry-run script can reuse the exact field values.
     */
    public static Case buildCase(Contact customer, Category category, String summary, String details, Order linkedOrder,
            Product_Batch__c batch, String sentiment) {
        Boolean safety = category.key == 'product_safety';
        Case newCase = new Case(
            RecordTypeId = fmcgRecordTypeId(),
            ContactId = customer.Id,
            AccountId = customer.AccountId,
            Case_Category__c = category.category,
            Sub_Category__c = category.subCategory,
            Case_Type__c = category.caseType,
            Priority = category.priority,
            Subject = (String.isBlank(summary) ? category.spoken : summary).left(255),
            Description = ('Logged by the ' + BRAND + ' voice assistant on ' + day(System.now()) + ' after OTP verification of the registered mobile ending '
                + lastFour(customer.MobilePhone) + '.\n\nCustomer said: ' + (details ?? summary ?? '')
                + (batch == null ? '' : '\nBatch code: ' + batch.Batch_Code__c)).left(32000),
            Order__c = linkedOrder?.Id,
            Order_ID__c = linkedOrder?.OrderNumber,
            Product_Batch__c = batch?.Id,
            Sentiment__c = validSentiment(sentiment)
        );
        if (safety) {
            newCase.Severity__c = 'Critical';
            newCase.Escalation_Reason__c = ('Safety (voice): ' + (summary ?? '')).left(ESCALATION_REASON_MAX);
        }
        applySafeDefaults(newCase);
        return newCase;
    }

    /**
     * Demo-safe insert: a dedicated origin and initial status, and the org's customer-email trigger flag off.
     * Dry-run any change here (savepoint, insert, check async/email/callout counts are 0, roll back).
     */
    private static void applySafeDefaults(Case newCase) {
        newCase.Origin = CASE_ORIGIN;
        newCase.Status = 'New';
        newCase.SDO_Service_Send_Email_Trigger__c = false;
    }

    /** Result of changing a case. */
    public class UpdateResult {
        public Boolean done = false;
        public String status;
        public String message;
    }

    /**
     * What the caller can do to an existing request: add_info (a note for the team; a case waiting on the customer
     * goes back to Working), escalate, callback (a high-priority task for the case owner), close (the caller confirms
     * it is resolved).
     */
    public static UpdateResult updateCase(String verificationId, String customerId, String caseNumber, String action, String customerWords, String sessionKey) {
        Contact customer = requireCustomer(verificationId, customerId);
        UpdateResult result = new UpdateResult();
        String wanted = normaliseCaseNumber(caseNumber);
        List<Case> found = String.isBlank(wanted) ? new List<Case>() : caseQuery(customer.Id, wanted, false, 1);
        if (found.isEmpty()) {
            result.message = 'Ask which request the caller means (call get_cases), then try again with its case number.';
            return result;
        }
        Case c = found[0];
        String what = (action ?? '').trim().toLowerCase();
        String words = (customerWords ?? '').trim();
        String note;
        if (c.IsClosed && what != 'callback') {
            result.status = statusWords(c.Status, true);
            result.message = 'Case ' + c.CaseNumber + ' is closed. Offer to log a new request if the issue is back.';
            return result;
        }
        if (what == 'add_info') {
            if (String.isBlank(words)) {
                result.message = 'Ask what the caller wants to add, then call again with their words.';
                return result;
            }
            insert new CaseComment(ParentId = c.Id, IsPublished = false,
                CommentBody = ('Customer update via the ' + BRAND + ' voice assistant on ' + day(System.now()) + ': ' + words).left(3900));
            if (c.Status == 'Waiting on Customer') {
                update new Case(Id = c.Id, Status = 'Working');
            }
            note = 'Your update was added to the case';
        } else if (what == 'escalate') {
            Case change = new Case(Id = c.Id, Status = 'Escalated',
                Escalation_Reason__c = ('Voice escalation: ' + (String.isBlank(words) ? 'no reason given' : words)).left(ESCALATION_REASON_MAX));
            if (c.Priority != 'Critical') {
                change.Priority = 'High';
            }
            update change;
            note = 'Escalated to a senior team';
        } else if (what == 'callback') {
            Task call = new Task(WhatId = c.Id, WhoId = customer.Id, Subject = 'Call back customer (requested via voice assistant)',
                Description = ('Customer asked for a call back on case ' + c.CaseNumber + '. ' + words).left(32000),
                Priority = 'High', Status = 'Not Started', ActivityDate = today());
            if (String.valueOf(c.OwnerId).startsWith('005')) {
                call.OwnerId = c.OwnerId;
            }
            insert call;
            note = 'A call back is requested from the team handling this case';
        } else if (what == 'close') {
            update new Case(Id = c.Id, Status = 'Closed', Customer_Happy_Code__c = 'Satisfied',
                Case_Feedback__c = String.isBlank(words) ? null : ('Customer confirmed resolved by voice: ' + words).left(32000));
            note = 'Closed as resolved, as you confirmed';
        } else {
            result.message = 'Unknown action. Use add_info, escalate, callback or close.';
            return result;
        }
        Case saved = caseQueryById(c.Id);
        result.done = true;
        result.status = statusWords(saved.Status, saved.IsClosed);
        Map<String, Object> card = caseRow(saved);
        card.put('action', what);
        card.put('note', note);
        card.put('words', String.isBlank(words) ? null : words.left(300));
        emit(sessionKey, 'case_updated', card, saved.Id);
        result.message = note + ' (case ' + saved.CaseNumber + ', now ' + result.status + '). Confirm this to the caller in one sentence. '
            + (what == 'callback' ? 'Do not promise a call-back time; none is recorded.' : 'Do not promise a resolution date.');
        return result;
    }

    // ------------------------------------------------------------------ feedback

    /**
     * Saves the caller's rating (1-5) on a case: the one named, or else the case created or discussed last in this
     * conversation.
     */
    public static String submitFeedback(String verificationId, String customerId, Integer rating, String comment, String caseNumber, String sessionKey) {
        Contact customer = requireCustomer(verificationId, customerId);
        if (rating == null || rating < 1 || rating > 5) {
            return 'Ask for a rating from 1 to 5.';
        }
        Case target = null;
        String wanted = normaliseCaseNumber(caseNumber);
        if (String.isNotBlank(wanted)) {
            List<Case> found = caseQuery(customer.Id, wanted, false, 1);
            target = found.isEmpty() ? null : found[0];
        }
        if (target == null && String.isNotBlank(sessionKey)) {
            for (WDR_Voice_Event__c event : [
                SELECT WDR_Case_Id__c FROM WDR_Voice_Event__c WHERE WDR_Session_Key__c = :sessionKey AND WDR_Case_Id__c != null
                WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1
            ]) {
                List<Case> found = [SELECT Id, CaseNumber, ContactId FROM Case WHERE Id = :event.WDR_Case_Id__c AND ContactId = :customer.Id WITH SYSTEM_MODE LIMIT 1];
                target = found.isEmpty() ? null : found[0];
            }
        }
        if (target == null) {
            emit(sessionKey, 'feedback', new Map<String, Object>{ 'rating' => rating, 'comment' => comment }, null);
            return 'Thanked: the rating is noted for this call (no request was discussed to attach it to). Thank the caller warmly.';
        }
        update new Case(Id = target.Id, CSAT__c = rating, Customer_Happy_Code__c = rating >= 4 ? 'Satisfied' : 'Not Satisfied',
            Case_Feedback__c = String.isBlank(comment) ? 'Voice assistant rating: ' + rating + '/5' : ('Voice assistant rating ' + rating + '/5: ' + comment).left(32000));
        emit(sessionKey, 'feedback', new Map<String, Object>{ 'rating' => rating, 'comment' => comment, 'number' => target.CaseNumber }, target.Id);
        return 'Saved the rating ' + rating + ' of 5 on case ' + target.CaseNumber + '. Thank the caller warmly and say goodbye.';
    }

    // ------------------------------------------------------------------ knowledge

    /**
     * Keyword match over the knowledge copy (the Einstein Agent User cannot read Knowledge). Title words weigh most.
     * @return up to two matching articles as guidance, or '' when none matched
     */
    public static String helpAnswer(String question, String sessionKey) {
        List<String> keywords = keywordsOf(question);
        if (keywords.isEmpty()) {
            return '';
        }
        List<WDR_Voice_Article__c> best = new List<WDR_Voice_Article__c>();
        List<Integer> bestScores = new List<Integer>();
        for (WDR_Voice_Article__c article : [
            SELECT WDR_Title__c, WDR_Summary__c, WDR_Body__c, WDR_Article_Number__c FROM WDR_Voice_Article__c WITH SYSTEM_MODE LIMIT 500
        ]) {
            String title = (article.WDR_Title__c ?? '').toLowerCase();
            String summary = (article.WDR_Summary__c ?? '').toLowerCase();
            String body = (article.WDR_Body__c ?? '').left(4000).toLowerCase();
            Integer score = 0;
            for (String keyword : keywords) {
                score += (title.contains(keyword) ? 3 : 0) + (summary.contains(keyword) ? 2 : 0) + (body.contains(keyword) ? 1 : 0);
            }
            if (score < 2) {
                continue;
            }
            Integer at = 0;
            while (at < bestScores.size() && bestScores[at] >= score) {
                at++;
            }
            if (at < 2) {
                if (at == best.size()) {
                    best.add(article);
                    bestScores.add(score);
                } else {
                    best.add(at, article);
                    bestScores.add(at, score);
                }
                if (best.size() > 2) {
                    best.remove(2);
                    bestScores.remove(2);
                }
            }
        }
        List<String> parts = new List<String>();
        for (WDR_Voice_Article__c article : best) {
            String text = brandSafe(((article.WDR_Summary__c ?? '') + ' ' + (article.WDR_Body__c ?? '')).normalizeSpace());
            parts.add('Article "' + brandSafe(article.WDR_Title__c) + '": ' + text.left(1500));
        }
        if (!best.isEmpty()) {
            WDR_Voice_Article__c top = best[0];
            emit(sessionKey, 'article', new Map<String, Object>{
                'title' => brandSafe(top.WDR_Title__c), 'number' => top.WDR_Article_Number__c,
                'snippet' => brandSafe(((top.WDR_Summary__c ?? '') + ' ' + (top.WDR_Body__c ?? '')).normalizeSpace()).left(420)
            }, null);
        }
        return String.join(parts, '\n\n');
    }

    private static final Set<String> STOP_WORDS = new Set<String>{
        'a', 'an', 'the', 'is', 'are', 'was', 'i', 'my', 'me', 'we', 'you', 'your', 'to', 'of', 'in', 'on', 'for', 'and', 'or',
        'how', 'what', 'why', 'when', 'where', 'which', 'do', 'does', 'did', 'can', 'could', 'should', 'would', 'will', 'please',
        'want', 'need', 'with', 'about', 'it', 'this', 'that', 'there', 'have', 'has', 'be', 'get', 'tell', 'policy', 'item', 'items'
    };

    @TestVisible
    private static List<String> keywordsOf(String question) {
        List<String> keywords = new List<String>();
        for (String word : (question ?? '').toLowerCase().replaceAll('[^a-z0-9 ]', ' ').normalizeSpace().split(' ')) {
            if (word.length() < 3 || STOP_WORDS.contains(word) || keywords.contains(word)) {
                continue;
            }
            keywords.add(word);
            if (word.endsWith('s') && word.length() > 4 && !keywords.contains(word.removeEnd('s'))) {
                keywords.add(word.removeEnd('s'));
            }
        }
        return keywords;
    }

    // ------------------------------------------------------------------ gateway support (REST)

    /** One card for the portal. */
    public class PortalEvent {
        public String type;
        public Object data;
        public Datetime at;
    }

    /**
     * Cards not yet shown for the session, oldest first; marks them shown.
     * @param sessionKey gateway session
     */
    public static List<PortalEvent> takeEvents(String sessionKey) {
        List<PortalEvent> events = new List<PortalEvent>();
        if (String.isBlank(sessionKey)) {
            return events;
        }
        List<WDR_Voice_Event__c> pending = [
            SELECT Id, WDR_Type__c, WDR_Payload__c, CreatedDate FROM WDR_Voice_Event__c
            WHERE WDR_Session_Key__c = :sessionKey AND WDR_Shown__c = false WITH SYSTEM_MODE ORDER BY CreatedDate, Name LIMIT 30
        ];
        for (WDR_Voice_Event__c row : pending) {
            PortalEvent event = new PortalEvent();
            event.type = row.WDR_Type__c;
            event.data = String.isBlank(row.WDR_Payload__c) ? null : JSON.deserializeUntyped(row.WDR_Payload__c);
            event.at = row.CreatedDate;
            events.add(event);
            row.WDR_Shown__c = true;
        }
        update pending;
        return events;
    }

    /**
     * Saves the call transcript on the verification and, as an internal comment, on every case created or changed
     * in the call.
     * @return case numbers the transcript was added to
     */
    public static List<String> saveTranscript(String sessionKey, String transcript) {
        List<String> numbers = new List<String>();
        if (String.isBlank(sessionKey) || String.isBlank(transcript)) {
            return numbers;
        }
        List<WDR_Voice_Verification__c> verifications = [
            SELECT Id FROM WDR_Voice_Verification__c WHERE WDR_Session_Key__c = :sessionKey WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 5
        ];
        for (WDR_Voice_Verification__c verification : verifications) {
            verification.WDR_Transcript__c = transcript.left(131000);
        }
        update verifications;
        Set<Id> touched = new Set<Id>();
        for (WDR_Voice_Event__c event : [
            SELECT WDR_Case_Id__c FROM WDR_Voice_Event__c
            WHERE WDR_Session_Key__c = :sessionKey AND WDR_Type__c IN ('case_created', 'case_updated', 'photo') AND WDR_Case_Id__c != null WITH SYSTEM_MODE
        ]) {
            touched.add(event.WDR_Case_Id__c);
        }
        List<CaseComment> comments = new List<CaseComment>();
        for (Case c : [SELECT Id, CaseNumber FROM Case WHERE Id IN :touched WITH SYSTEM_MODE]) {
            String header = BRAND + ' voice assistant call transcript (' + day(System.now()) + '):\n';
            comments.add(new CaseComment(ParentId = c.Id, IsPublished = false,
                CommentBody = (header + transcript).left(3990)));
            numbers.add(c.CaseNumber);
        }
        insert comments;
        return numbers;
    }

    /**
     * Attaches a photo the caller uploaded on the portal to one of their cases (only a case of the profile verified
     * in this session).
     * @return the case number it was attached to
     */
    public static String attachPhoto(String sessionKey, String caseNumber, String fileName, Blob data) {
        List<WDR_Voice_Verification__c> verifications = [
            SELECT WDR_Selected_Customer__c, WDR_Verified_At__c FROM WDR_Voice_Verification__c
            WHERE WDR_Session_Key__c = :sessionKey AND WDR_Verified__c = true AND WDR_Selected_Customer__c != null
            WITH SYSTEM_MODE ORDER BY WDR_Verified_At__c DESC LIMIT 1
        ];
        if (verifications.isEmpty() || verifications[0].WDR_Verified_At__c < System.now().addHours(-SESSION_HOURS)) {
            throw new VoiceException('Please verify with your registered mobile first.');
        }
        Id customerId = verifications[0].WDR_Selected_Customer__c;
        Case target = null;
        String wanted = normaliseCaseNumber(caseNumber);
        if (String.isNotBlank(wanted)) {
            List<Case> found = caseQuery(customerId, wanted, false, 1);
            target = found.isEmpty() ? null : found[0];
        }
        if (target == null) {
            for (WDR_Voice_Event__c event : [
                SELECT WDR_Case_Id__c FROM WDR_Voice_Event__c WHERE WDR_Session_Key__c = :sessionKey AND WDR_Case_Id__c != null
                WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1
            ]) {
                List<Case> found = [SELECT Id, CaseNumber, ContactId FROM Case WHERE Id = :event.WDR_Case_Id__c AND ContactId = :customerId WITH SYSTEM_MODE LIMIT 1];
                target = found.isEmpty() ? null : found[0];
            }
        }
        if (target == null) {
            throw new VoiceException('Open or log a request first, then add the photo to it.');
        }
        String name = String.isBlank(fileName) ? 'voice-photo.jpg' : fileName.replaceAll('[^A-Za-z0-9._-]', '_').left(80);
        insert new ContentVersion(Title = 'Customer photo (voice assistant) ' + target.CaseNumber, PathOnClient = name, VersionData = data,
            FirstPublishLocationId = target.Id);
        emit(sessionKey, 'photo', new Map<String, Object>{ 'number' => target.CaseNumber, 'file' => name }, target.Id);
        return target.CaseNumber;
    }

    // ------------------------------------------------------------------ events

    /**
     * Records a card for the portal. Never fails the caller's action.
     */
    public static void emit(String sessionKey, String type, Object data, Id caseId) {
        if (String.isBlank(sessionKey)) {
            return;
        }
        try {
            insert new WDR_Voice_Event__c(WDR_Session_Key__c = clip(sessionKey, 64), WDR_Type__c = type,
                WDR_Payload__c = JSON.serialize(data, true).left(131000), WDR_Case_Id__c = caseId);
        } catch (Exception cardError) {
            System.debug(LoggingLevel.WARN, 'voice card not saved: ' + cardError.getMessage());
        }
    }

    // ------------------------------------------------------------------ data helpers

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

    private static List<Order> ordersFor(Contact customer, String orderNumber, Integer max) {
        Set<Id> ids = new Set<Id>();
        for (Case c : [SELECT Order__c FROM Case WHERE ContactId = :customer.Id AND Order__c != null WITH SYSTEM_MODE LIMIT 500]) {
            ids.add(c.Order__c);
        }
        for (Order o : [SELECT Id FROM Order WHERE BillToContactId = :customer.Id OR ShipToContactId = :customer.Id WITH SYSTEM_MODE LIMIT 200]) {
            ids.add(o.Id);
        }
        if (String.isNotBlank(orderNumber)) {
            return [
                SELECT Id, OrderNumber, Status, EffectiveDate, TotalAmount, (SELECT Quantity, TotalPrice, Product2.Name FROM OrderItems ORDER BY TotalPrice DESC LIMIT 10)
                FROM Order WHERE Id IN :ids AND OrderNumber = :orderNumber WITH SYSTEM_MODE LIMIT 1
            ];
        }
        return [
            SELECT Id, OrderNumber, Status, EffectiveDate, TotalAmount, (SELECT Quantity, TotalPrice, Product2.Name FROM OrderItems ORDER BY TotalPrice DESC LIMIT 10)
            FROM Order WHERE Id IN :ids WITH SYSTEM_MODE ORDER BY EffectiveDate DESC, OrderNumber DESC LIMIT :max
        ];
    }

    private static List<Case> caseQuery(Id contactId, String caseNumber, Boolean openOnly, Integer max) {
        String soql = 'SELECT Id, CaseNumber, Subject, Status, IsClosed, Priority, Origin, CreatedDate, LastModifiedDate, OwnerId, '
            + 'Case_Category__c, Sub_Category__c, Escalation_Reason__c, Order_ID__c, CSAT__c, SDO_Service_Resolution__c, '
            + 'Order__r.OrderNumber, Order__r.Status FROM Case WHERE ContactId = :contactId'
            + (String.isNotBlank(caseNumber) ? ' AND CaseNumber = :caseNumber' : '')
            + (openOnly ? ' AND IsClosed = false' : '')
            + ' WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT :max';
        return Database.query(soql);
    }

    private static Case caseQueryById(Id caseId) {
        return [
            SELECT Id, CaseNumber, Subject, Status, IsClosed, Priority, Origin, CreatedDate, LastModifiedDate, OwnerId,
                Case_Category__c, Sub_Category__c, Escalation_Reason__c, Order_ID__c, CSAT__c, SDO_Service_Resolution__c,
                Order__r.OrderNumber, Order__r.Status
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE
        ];
    }

    private static Map<String, Object> caseRow(Case c) {
        return new Map<String, Object>{
            'number' => c.CaseNumber,
            'subject' => brandSafe(c.Subject),
            'status' => statusWords(c.Status, c.IsClosed),
            'rawStatus' => c.Status,
            'closed' => c.IsClosed,
            'category' => c.Case_Category__c,
            'created' => day(c.CreatedDate),
            'order' => c.Order__r?.OrderNumber
        };
    }

    private static Map<String, Object> orderMap(Order o, Boolean withItems) {
        Map<String, Object> row = new Map<String, Object>{
            'number' => o.OrderNumber,
            'date' => day(o.EffectiveDate),
            'status' => orderStatusWords(o.Status),
            'rawStatus' => o.Status,
            'amount' => rupees(o.TotalAmount),
            'itemCount' => o.OrderItems.size(),
            'headline' => itemSummary(o)
        };
        if (withItems) {
            List<Object> items = new List<Object>();
            for (OrderItem item : o.OrderItems) {
                items.add(new Map<String, Object>{
                    'name' => brandSafe(item.Product2?.Name ?? 'Item'), 'qty' => item.Quantity, 'price' => rupees(item.TotalPrice)
                });
            }
            row.put('items', items);
        }
        return row;
    }

    private static String itemSummary(Order o) {
        if (o.OrderItems == null || o.OrderItems.isEmpty()) {
            return 'no items recorded';
        }
        List<String> names = new List<String>();
        for (OrderItem item : o.OrderItems) {
            if (names.size() < 2) {
                names.add(brandSafe(item.Product2?.Name ?? 'item'));
            }
        }
        Integer more = o.OrderItems.size() - names.size();
        return String.join(names, ' and ') + (more > 0 ? ' and ' + more + ' more' : '');
    }

    private static List<Object> sortTimeline(List<Map<String, Object>> rows) {
        // newest first, dates formatted for display
        List<Map<String, Object>> sorted = new List<Map<String, Object>>();
        for (Map<String, Object> row : rows) {
            if (row.get('at') == null) {
                continue;
            }
            Integer at = 0;
            while (at < sorted.size() && ((Datetime) sorted[at].get('at')) >= (Datetime) row.get('at')) {
                at++;
            }
            if (at == sorted.size()) {
                sorted.add(row);
            } else {
                sorted.add(at, row);
            }
        }
        List<Object> result = new List<Object>();
        for (Map<String, Object> row : sorted) {
            if (result.size() == 8) {
                break;
            }
            result.add(new Map<String, Object>{ 'date' => day((Datetime) row.get('at')), 'kind' => row.get('kind'), 'label' => row.get('label') });
        }
        return result;
    }

    /** Customer-facing words for the case status values used in this org. */
    public static String statusWords(String status, Boolean closed) {
        if (closed == true || status == 'Closed') {
            return 'closed';
        }
        switch on status {
            when 'New' {
                return 'registered, waiting to be picked up by the team';
            }
            when 'Working' {
                return 'being worked on by the team';
            }
            when 'Waiting on Customer' {
                return 'waiting for information from you';
            }
            when 'Reply Received' {
                return 'with the team, reviewing your latest reply';
            }
            when 'Escalated' {
                return 'escalated to a senior team';
            }
            when null {
                return 'open';
            }
            when else {
                return status.toLowerCase();
            }
        }
    }

    /** Customer-facing words for the order status values used in this org. */
    public static String orderStatusWords(String status) {
        switch on status {
            when 'Draft' {
                return 'being processed';
            }
            when 'Activated' {
                return 'confirmed, not delivered yet';
            }
            when 'Delivered' {
                return 'delivered';
            }
            when null {
                return 'status not recorded';
            }
            when else {
                return status.toLowerCase();
            }
        }
    }

    /** @return the category keys, comma-separated */
    public static String categoryKeys() {
        List<String> keys = new List<String>();
        for (Category category : CATEGORIES) {
            keys.add(category.key);
        }
        return String.join(keys, ', ');
    }

    /** @return the category, or null */
    public static Category categoryOf(String key) {
        String wanted = (key ?? '').trim().toLowerCase();
        for (Category category : CATEGORIES) {
            if (category.key == wanted) {
                return category;
            }
        }
        return null;
    }

    private static Id fmcgRecordTypeId() {
        return Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get(CASE_RECORD_TYPE)?.getRecordTypeId();
    }

    private static String validSentiment(String sentiment) {
        Set<String> allowed = new Set<String>{ 'Positive', 'Neutral', 'Negative', 'Frustrated', 'Urgent' };
        String value = String.isBlank(sentiment) ? null : sentiment.trim().toLowerCase().capitalize();
        return allowed.contains(value) ? value : null;
    }

    private static WDR_Voice_Verification__c loadVerification(String verificationId) {
        Id key = toId(verificationId);
        if (key == null || key.getSObjectType() != WDR_Voice_Verification__c.SObjectType) {
            return null;
        }
        List<WDR_Voice_Verification__c> rows = [
            SELECT Id, WDR_Mobile__c, WDR_OTP__c, WDR_OTP_Expires_At__c, WDR_Attempts__c, WDR_Verified__c, WDR_Verified_At__c,
                WDR_Customer_Ids__c, WDR_Selected_Customer__c, WDR_Session_Key__c
            FROM WDR_Voice_Verification__c WHERE Id = :key WITH SYSTEM_MODE LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static WDR_Voice_Verification__c requireVerified(String verificationId) {
        WDR_Voice_Verification__c verification = loadVerification(verificationId);
        if (verification == null || !verification.WDR_Verified__c) {
            throw new VoiceException('The caller is not verified yet. Ask for the registered mobile number and the OTP first.');
        }
        if (verification.WDR_Verified_At__c < System.now().addHours(-SESSION_HOURS)) {
            throw new VoiceException('The verification has expired. Verify the caller again with a new OTP.');
        }
        return verification;
    }

    private static Contact requireCustomer(String verificationId, String customerId) {
        WDR_Voice_Verification__c verification = requireVerified(verificationId);
        Id chosen = toId(customerId) ?? verification.WDR_Selected_Customer__c;
        if (chosen == null || !verification.WDR_Customer_Ids__c.split(',').contains(String.valueOf(chosen))) {
            throw new VoiceException('No customer profile is chosen yet. Ask whose profile the caller wants to talk about.');
        }
        return [
            SELECT Id, Name, FirstName, Email, MobilePhone, MailingCity, AccountId, CreatedDate
            FROM Contact WHERE Id = :chosen WITH SYSTEM_MODE
        ];
    }

    private static List<Contact> registeredCustomers(WDR_Voice_Verification__c verification) {
        Set<Id> ids = new Set<Id>();
        for (String customerId : verification.WDR_Customer_Ids__c.split(',')) {
            ids.add(customerId);
        }
        return [SELECT Id, Name, FirstName FROM Contact WHERE Id IN :ids WITH SYSTEM_MODE ORDER BY Name];
    }

    private static String describeChoices(List<Contact> customers) {
        List<String> names = new List<String>();
        for (Contact customer : customers) {
            names.add(customer.Name);
        }
        return String.join(names, '; ');
    }

    private static Boolean nameMatches(String name, String hintText) {
        for (String part : (name ?? '').toLowerCase().split(' ')) {
            if (part.length() >= 3 && hintText.contains(part)) {
                return true;
            }
        }
        return false;
    }

    private static String firstName(Contact customer) {
        if (customer == null) {
            return null;
        }
        return String.isNotBlank(customer.FirstName) ? customer.FirstName : customer.Name.split(' ')[0];
    }

    // ------------------------------------------------------------------ text helpers

    /** Demo data carries another retailer's name in places; the WD Retail portal speaks and shows its own brand. */
    @TestVisible
    private static String brandSafe(String text) {
        return text == null ? null : text.replaceAll('(?i)decathlon', BRAND);
    }

    /** The newest part of an email reply, without the quoted history. */
    @TestVisible
    private static String latestReply(String body) {
        String text = (body ?? '').replace('\r', '');
        for (String marker : new List<String>{ '\nOn ', '\nFrom:', '-----Original', '\n>', '________________' }) {
            Integer at = text.indexOf(marker);
            if (at > 40) {
                text = text.left(at);
            }
        }
        return text.normalizeSpace();
    }

    private static String plain(String html) {
        return html == null ? '' : html.replaceAll('<br\\s*/?>', '. ').replaceAll('</(p|li|div)>', '. ').replaceAll('<[^>]+>', ' ')
            .unescapeHtml4().normalizeSpace();
    }

    private static String shortSubject(String subject) {
        String text = (subject ?? 'service request').normalizeSpace();
        return text.length() <= 70 ? text : text.left(67) + '...';
    }

    private static String maskEmail(String email) {
        if (String.isBlank(email) || !email.contains('@')) {
            return 'not recorded';
        }
        String local = email.substringBefore('@');
        return local.left(1) + '***@' + email.substringAfter('@');
    }

    private static String lastFour(String phone) {
        String digits = digitsOnly(phone);
        return digits.length() < 4 ? '----' : digits.right(4);
    }

    /** ₹ with Indian grouping, no decimals for whole rupees. */
    @TestVisible
    private static String rupees(Decimal amount) {
        if (amount == null) {
            return 'amount not recorded';
        }
        Long whole = amount.setScale(0, System.RoundingMode.HALF_UP).longValue();
        String digits = String.valueOf(Math.abs(whole));
        String grouped = digits.length() <= 3 ? digits : digits.right(3);
        String rest = digits.length() <= 3 ? '' : digits.left(digits.length() - 3);
        while (rest.length() > 2) {
            grouped = rest.right(2) + ',' + grouped;
            rest = rest.left(rest.length() - 2);
        }
        if (rest.length() > 0) {
            grouped = rest + ',' + grouped;
        }
        return (whole < 0 ? '-' : '') + '₹' + grouped;
    }

    private static String normaliseOrderNumber(String value) {
        String digits = digitsOnly(value);
        return String.isBlank(digits) ? null : digits.leftPad(8, '0');
    }

    private static String normaliseCaseNumber(String value) {
        String digits = digitsOnly(value);
        return String.isBlank(digits) ? null : digits.leftPad(8, '0');
    }

    private static Date today() {
        return Datetime.now().date();
    }

    private static String day(Datetime value) {
        return value == null ? null : value.format('dd MMM yyyy', TIME_ZONE);
    }

    private static String day(Date value) {
        return value == null ? null : Datetime.newInstance(value, Time.newInstance(12, 0, 0, 0)).format('dd MMM yyyy');
    }

    private static String month(Datetime value) {
        return value == null ? 'an unknown date' : value.format('MMM yyyy', TIME_ZONE);
    }

    private static String clip(String value, Integer size) {
        return value == null ? null : value.left(size);
    }

    private static Id toId(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            return Id.valueOf(value.trim());
        } catch (StringException notAnId) {
            return null;
        }
    }

    private static String digitsOnly(String value) {
        return value == null ? '' : value.replaceAll('[^0-9]', '');
    }

    private static String lastTenDigits(String value) {
        String digits = digitsOnly(value);
        return digits.length() < 10 ? null : digits.right(10);
    }
}
