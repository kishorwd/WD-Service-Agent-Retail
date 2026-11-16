// WD Retail voice demo data, part 2: cases with email threads for the three demo customers.
// History cases (resolved) are created first and become the matched "similar case" of the live ones.
// Cases are inserted with Origin = Voice and switched to Email afterwards, so the org's create-only
// "Create Work Order From Case" flow does not spawn work orders for demo data. Emails are records only;
// nothing is sent. Incoming emails let the org's own automation build the AI summary, the Agentforce NBA
// and the draft reply. Idempotent per External_ID__c.
// Run: sf apex run -o DecathlonAI -f scripts/voice-demo/demo-data-2-cases-emails.apex
Id fmcg = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('FMCG_Case').getRecordTypeId();
String SUPPORT = 'care@wdretail.example';
Map<String, Account> customer = new Map<String, Account>();
for (Account a : [SELECT Id, AccountNumber, PersonContactId, FirstName, LastName, PersonEmail FROM Account WHERE AccountNumber LIKE 'WDR-100%']) {
    customer.put(a.AccountNumber, a);
}
Map<String, Order> orderByKey = new Map<String, Order>();
for (Order o : [SELECT Id, OrderNumber, External_ID__c FROM Order WHERE External_ID__c LIKE 'WDR-DEMO-O%']) {
    orderByKey.put(o.External_ID__c, o);
}
Set<String> done = new Set<String>();
for (Case c : [SELECT External_ID__c FROM Case WHERE External_ID__c LIKE 'WDR-DEMO-C%']) {
    done.add(c.External_ID__c);
}

// case spec: key, customer, order key, created (GMT), subject, category, sub, type, priority, sentiment, product category, product name, classification
List<Object[]> specs = new List<Object[]>{
    new Object[]{ 'WDR-DEMO-C-H2', 'WDR-10021', 'WDR-DEMO-O2', Datetime.newInstanceGmt(2026, 9, 16, 6, 10, 0), 'Order 00000230 not delivered yet, promised by 15 Sep', 'Order & Delivery', 'Order Not Delivered', 'Complaint', 'Medium', 'Neutral', 'Sports Equipment', 'Kalenji Run One running shoes, Perfly BR100 rackets', null },
    new Object[]{ 'WDR-DEMO-C-H1', 'WDR-10022', 'WDR-DEMO-O4', Datetime.newInstanceGmt(2026, 9, 5, 4, 40, 0), 'Sole coming off on HW100 walking shoes (order 00000232)', 'Product Issue', 'Quality Issue', 'Complaint', 'Medium', 'Negative', 'Footwear', 'HW100 walking shoes', null },
    new Object[]{ 'WDR-DEMO-C-H3', 'WDR-10023', 'WDR-DEMO-O6', Datetime.newInstanceGmt(2026, 9, 20, 7, 0, 0), 'Refund of Rs 299 not received for returned racket (order 00000234)', 'Billing & Payments', 'Refund Delay', 'Complaint', 'Medium', 'Negative', 'Sports Equipment', 'Perfly BR100 badminton racket', null },
    new Object[]{ 'WDR-DEMO-C1', 'WDR-10021', 'WDR-DEMO-O1', Datetime.newInstanceGmt(2026, 11, 12, 4, 10, 0), 'Sole separating on Jogflow running shoes after two runs (order 00000229)', 'Product Issue', 'Quality Issue', 'Complaint', 'High', 'Negative', 'Footwear', 'Jogflow 190.1 running shoes', 'COMPLEX' },
    new Object[]{ 'WDR-DEMO-C3', 'WDR-10022', 'WDR-DEMO-O3', Datetime.newInstanceGmt(2026, 11, 13, 8, 50, 0), 'Order 00000231 not delivered, tracking stuck at Bhiwandi hub since 11 Nov', 'Order & Delivery', 'Order Not Delivered', 'Complaint', 'High', 'Frustrated', 'Outdoor & Camping', 'Arpenaz 20 hiking shoes, Nature hiking backpack', 'COMPLEX' },
    new Object[]{ 'WDR-DEMO-C5', 'WDR-10023', 'WDR-DEMO-O5', Datetime.newInstanceGmt(2026, 11, 11, 5, 30, 0), 'Refund of Rs 3,699 not received for returned Jogflow shoes (order 00000233)', 'Billing & Payments', 'Refund Delay', 'Complaint', 'High', 'Frustrated', 'Footwear', 'Jogflow 190.1 running shoes', 'COMPLEX' },
    new Object[]{ 'WDR-DEMO-C6', 'WDR-10023', null, Datetime.newInstanceGmt(2026, 11, 15, 7, 0, 0), 'Coupon FESTIVE15 shows not applicable at checkout', 'Promotion & Offers', 'Coupon Issue', 'Inquiry', 'Low', 'Neutral', 'Footwear', 'HW100 walking shoes', 'FCR' }
};

// email spec: case key, incoming?, sent (GMT), subject, body
List<Object[]> mails = new List<Object[]>{
    // ---- H2: Priya, late delivery in September (resolved)
    new Object[]{ 'WDR-DEMO-C-H2', true, Datetime.newInstanceGmt(2026, 9, 16, 6, 10, 0), 'Order 00000230 not delivered yet, promised by 15 Sep',
        'Hi WD Retail team,\n\nI ordered Kalenji Run One running shoes and two Perfly badminton rackets on 12 Sep (order 00000230). Delivery was promised by 15 Sep, but tracking still shows "In transit" at the Hoskote hub. I need the rackets for a club tournament this weekend. Could you please check?\n\nThanks,\nPriya Nair' },
    new Object[]{ 'WDR-DEMO-C-H2', false, Datetime.newInstanceGmt(2026, 9, 16, 10, 30, 0), 'Re: Order 00000230 not delivered yet, promised by 15 Sep',
        'Hi Priya,\n\nThank you for writing to us, and sorry for the delay. Your parcel was held at our courier partner\'s Hoskote hub because of a sorting backlog. We have escalated it and it is now in the priority lane, with a revised delivery date of 18 Sep.\n\nAs this is later than we promised, we will refund the Rs 99 delivery fee to your original payment method once the order is delivered.\n\nWarm regards,\nSneha\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C-H2', true, Datetime.newInstanceGmt(2026, 9, 18, 13, 0, 0), 'Re: Order 00000230 not delivered yet, promised by 15 Sep',
        'Hi Sneha,\n\nReceived the parcel today, just in time for the tournament. Thanks for the quick help.\n\nPriya' },
    new Object[]{ 'WDR-DEMO-C-H2', false, Datetime.newInstanceGmt(2026, 9, 19, 5, 0, 0), 'Re: Order 00000230 not delivered yet, promised by 15 Sep',
        'Hi Priya,\n\nGlad it reached you in time. The Rs 99 delivery fee refund has been initiated and will reflect within 5 to 7 business days. We are closing this request; just reply if you need anything else.\n\nAll the best for the tournament!\nSneha\nWD Retail Care' },
    // ---- H1: Rohan, HW100 sole defect in September (resolved with a replacement)
    new Object[]{ 'WDR-DEMO-C-H1', true, Datetime.newInstanceGmt(2026, 9, 5, 4, 40, 0), 'Sole coming off on HW100 walking shoes (order 00000232)',
        'Hello,\n\nI bought HW100 walking shoes (UK 9) on 14 Aug, order 00000232. After about three weeks of daily walks, the sole on the right shoe has started peeling off near the toe. I have only used them on regular roads. Is this covered under warranty?\n\nRegards,\nRohan Mehta' },
    new Object[]{ 'WDR-DEMO-C-H1', false, Datetime.newInstanceGmt(2026, 9, 5, 9, 15, 0), 'Re: Sole coming off on HW100 walking shoes (order 00000232)',
        'Hi Rohan,\n\nWe are sorry about this. It looks like a sole bonding issue, which is covered under our quality guarantee. To process it, please reply with:\n1. A clear photo of the separated sole.\n2. A photo of the size label inside the tongue.\n\nOnce we verify them, we will arrange a free replacement or a full refund, whichever you prefer.\n\nRegards,\nKaran\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C-H1', true, Datetime.newInstanceGmt(2026, 9, 6, 3, 20, 0), 'Re: Sole coming off on HW100 walking shoes (order 00000232)',
        'Hi Karan,\n\nPhotos of the sole and the size label are attached. I would prefer a replacement in the same size, UK 9.\n\nRohan' },
    new Object[]{ 'WDR-DEMO-C-H1', false, Datetime.newInstanceGmt(2026, 9, 6, 11, 0, 0), 'Re: Sole coming off on HW100 walking shoes (order 00000232)',
        'Hi Rohan,\n\nThank you. Our quality team has confirmed a manufacturing defect in the sole adhesive. A replacement pair of HW100 (UK 9) was dispatched today. Our courier will collect the defective pair when they deliver the new one, so there is no need to pack it.\n\nRegards,\nKaran\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C-H1', true, Datetime.newInstanceGmt(2026, 9, 9, 12, 0, 0), 'Re: Sole coming off on HW100 walking shoes (order 00000232)',
        'Got the new pair today and the courier took the old one. Thanks for sorting it out so quickly!\n\nRohan' },
    // ---- H3: Arjun, racket refund in September (resolved with a UTR)
    new Object[]{ 'WDR-DEMO-C-H3', true, Datetime.newInstanceGmt(2026, 9, 20, 7, 0, 0), 'Refund of Rs 299 not received for returned racket (order 00000234)',
        'Hi,\n\nOne of the two Perfly BR100 rackets in order 00000234 arrived with a broken string, so I returned it on 12 Sep. I was told the refund of Rs 299 would come to my UPI account within 5 to 7 business days, but I have not received it yet.\n\nArjun Kulkarni' },
    new Object[]{ 'WDR-DEMO-C-H3', false, Datetime.newInstanceGmt(2026, 9, 20, 11, 0, 0), 'Re: Refund of Rs 299 not received for returned racket (order 00000234)',
        'Hi Arjun,\n\nYour refund of Rs 299 was processed on 13 Sep (reference RFD-58213). UPI refunds usually reflect within 5 to 7 business days, so it should be credited by 22 Sep. If it is not, please reply here and we will raise it with our payments team.\n\nRegards,\nSneha\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C-H3', true, Datetime.newInstanceGmt(2026, 9, 23, 4, 30, 0), 'Re: Refund of Rs 299 not received for returned racket (order 00000234)',
        'Hi Sneha,\n\nIt is 23 Sep and I still cannot see the refund. Please check.\n\nArjun' },
    new Object[]{ 'WDR-DEMO-C-H3', false, Datetime.newInstanceGmt(2026, 9, 23, 10, 0, 0), 'Re: Refund of Rs 299 not received for returned racket (order 00000234)',
        'Hi Arjun,\n\nWe checked with our payment partner. The refund was credited to your UPI-linked bank account on 22 Sep with UTR 426512839012. Some banks show it as a "Reversal" entry, so please search your statement for this UTR.\n\nRegards,\nSneha\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C-H3', true, Datetime.newInstanceGmt(2026, 9, 23, 13, 30, 0), 'Re: Refund of Rs 299 not received for returned racket (order 00000234)',
        'Found it, it was shown as a reversal. Thank you.\n\nArjun' },
    // ---- C1: Priya, Jogflow sole separating (live, waiting on customer for photos)
    new Object[]{ 'WDR-DEMO-C1', true, Datetime.newInstanceGmt(2026, 11, 12, 4, 10, 0), 'Sole separating on Jogflow running shoes after two runs (order 00000229)',
        'Hi WD Retail,\n\nI received my Jogflow 190.1 running shoes (UK 8) on 6 Nov as part of order 00000229. I have used them for exactly two runs and the sole of the left shoe is already separating from the upper near the heel. I am training for the Bengaluru 10K on 30 Nov, so this is quite worrying.\n\nCould you please replace them, or tell me what my options are?\n\nThanks,\nPriya Nair' },
    new Object[]{ 'WDR-DEMO-C1', false, Datetime.newInstanceGmt(2026, 11, 12, 9, 45, 0), 'Re: Sole separating on Jogflow running shoes after two runs (order 00000229)',
        'Hi Priya,\n\nThank you for letting us know, and we are sorry the shoes let you down so early. Sole separation within a few days of use is covered under our quality guarantee, so you can choose a free replacement or a full refund.\n\nTo process it, please reply with:\n1. A clear photo of the separated sole.\n2. A photo of the size label inside the tongue.\n\nRegards,\nSneha\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C1', true, Datetime.newInstanceGmt(2026, 11, 13, 3, 30, 0), 'Re: Sole separating on Jogflow running shoes after two runs (order 00000229)',
        'Hi Sneha,\n\nI would prefer a replacement in the same size, UK 8, as I need them before the race on 30 Nov. I am travelling today, so I will share the photos as soon as I can.\n\nPriya' },
    new Object[]{ 'WDR-DEMO-C1', false, Datetime.newInstanceGmt(2026, 11, 13, 6, 0, 0), 'Re: Sole separating on Jogflow running shoes after two runs (order 00000229)',
        'Hi Priya,\n\nNoted: a replacement in the same size, UK 8. We have reserved a pair for you. We only need the two photos (the separated sole and the size label) to book the exchange pickup. You can reply to this email with them, or add them through the WD Retail Care assistant.\n\nRegards,\nSneha\nWD Retail Care' },
    // ---- C3: Rohan, order stuck at the courier hub (live, customer frustrated)
    new Object[]{ 'WDR-DEMO-C3', true, Datetime.newInstanceGmt(2026, 11, 13, 8, 50, 0), 'Order 00000231 not delivered, tracking stuck at Bhiwandi hub since 11 Nov',
        'Hello,\n\nI ordered the Quechua Arpenaz 20 hiking shoes and the Nature hiking backpack on 8 Nov (order 00000231). The delivery date shown was 12 Nov, but tracking has been stuck at "Arrived at Bhiwandi hub" since 11 Nov. I am leaving for the Kedarkantha trek on 21 Nov and need both items before that.\n\nPlease check what is going on.\n\nRohan Mehta' },
    new Object[]{ 'WDR-DEMO-C3', false, Datetime.newInstanceGmt(2026, 11, 13, 12, 30, 0), 'Re: Order 00000231 not delivered, tracking stuck at Bhiwandi hub since 11 Nov',
        'Hi Rohan,\n\nSorry for the trouble. Your parcel is held at our courier partner\'s Bhiwandi hub because of a sorting backlog after the festive sale. We have raised a priority request with them (reference CP-77412) and expect an update within 48 hours.\n\nIf it has not moved by 16 Nov, we can either cancel the order with a full refund, or re-dispatch the items by express delivery from our Mumbai store so they reach you before your trek.\n\nRegards,\nKaran\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C3', true, Datetime.newInstanceGmt(2026, 11, 15, 5, 15, 0), 'Re: Order 00000231 not delivered, tracking stuck at Bhiwandi hub since 11 Nov',
        'Hi Karan,\n\nIt has been almost 48 hours and the tracking still has not changed. This is really frustrating. If the items cannot reach me by 19 Nov, please tell me how to cancel the order and get my money back, because I will have to buy them from a store instead.\n\nRohan' },
    // ---- C5: Arjun, refund delay after a return (live, escalated)
    new Object[]{ 'WDR-DEMO-C5', true, Datetime.newInstanceGmt(2026, 11, 11, 5, 30, 0), 'Refund of Rs 3,699 not received for returned Jogflow shoes (order 00000233)',
        'Hi,\n\nI returned the Jogflow 190.1 running shoes from order 00000233 because they were a size too small. The pickup was done on 4 Nov, and I got a message that the refund of Rs 3,699 was initiated on 5 Nov. It has been almost a week and nothing has come into my account yet.\n\nCan you please check the status?\n\nThanks,\nArjun Kulkarni' },
    new Object[]{ 'WDR-DEMO-C5', false, Datetime.newInstanceGmt(2026, 11, 11, 10, 0, 0), 'Re: Refund of Rs 3,699 not received for returned Jogflow shoes (order 00000233)',
        'Hi Arjun,\n\nThanks for reaching out. Your return reached our warehouse on 5 Nov and the refund of Rs 3,699 was processed the same day to your original UPI payment (reference RFD-61904). UPI refunds take 5 to 7 business days, so it should reach your bank by 14 Nov.\n\nIf you do not see it by then, just reply here and we will chase it with our payment partner.\n\nRegards,\nSneha\nWD Retail Care' },
    new Object[]{ 'WDR-DEMO-C5', true, Datetime.newInstanceGmt(2026, 11, 14, 13, 0, 0), 'Re: Refund of Rs 3,699 not received for returned Jogflow shoes (order 00000233)',
        'Hi Sneha,\n\nToday is 14 Nov and the refund is still not in my account. Seven business days are over now. Please escalate this; I would like a proper update with the bank reference number (UTR).\n\nArjun' },
    // ---- C6: Arjun, coupon question (new, simple)
    new Object[]{ 'WDR-DEMO-C6', true, Datetime.newInstanceGmt(2026, 11, 15, 7, 0, 0), 'Coupon FESTIVE15 shows not applicable at checkout',
        'Hi,\n\nI am trying to buy a pair of HW100 walking shoes for my father on the WD Retail website, but the coupon FESTIVE15 from your festive sale email says "not applicable" at checkout. The cart value is Rs 2,299. Is the coupon still valid, and does it apply to footwear?\n\nArjun Kulkarni' }
};

// ---- cases
Map<String, Case> caseByKey = new Map<String, Case>();
List<Case> newCases = new List<Case>();
for (Object[] s : specs) {
    String key = (String) s[0];
    if (done.contains(key)) {
        continue;
    }
    Account a = customer.get((String) s[1]);
    Order o = s[2] == null ? null : orderByKey.get((String) s[2]);
    String firstBody = '';
    for (Object[] m : mails) {
        if ((String) m[0] == key) {
            firstBody = (String) m[4];
            break;
        }
    }
    Case c = new Case(RecordTypeId = fmcg, AccountId = a.Id, ContactId = a.PersonContactId, Origin = 'Voice', Status = 'New',
        Subject = (String) s[4], Description = firstBody, Case_Category__c = (String) s[5], Sub_Category__c = (String) s[6],
        Case_Type__c = (String) s[7], Priority = (String) s[8], Sentiment__c = (String) s[9], Product_Category__c = (String) s[10],
        Case_Classification__c = (String) s[12], External_ID__c = key,
        Order__c = o?.Id, Order_ID__c = o?.OrderNumber, SuppliedName = a.FirstName + ' ' + a.LastName,
        SDO_Service_Send_Email_Trigger__c = false, CreatedDate = (Datetime) s[3]);
    if ((String) s[5] == 'Order & Delivery') {
        c.Fulfillment_Partner__c = 'Courier';
    }
    newCases.add(c);
    caseByKey.put(key, c);
}
insert newCases;

// matched similar cases: live case -> resolved history case
Map<String, String> matched = new Map<String, String>{ 'WDR-DEMO-C1' => 'WDR-DEMO-C-H1', 'WDR-DEMO-C3' => 'WDR-DEMO-C-H2', 'WDR-DEMO-C5' => 'WDR-DEMO-C-H3' };
Map<String, Id> idByKey = new Map<String, Id>();
for (Case c : [SELECT Id, External_ID__c FROM Case WHERE External_ID__c LIKE 'WDR-DEMO-C%']) {
    idByKey.put(c.External_ID__c, c.Id);
}
List<Case> links = new List<Case>();
for (String live : matched.keySet()) {
    if (caseByKey.containsKey(live)) {
        links.add(new Case(Id = idByKey.get(live), Matched_Case_Id_c__c = idByKey.get(matched.get(live))));
    }
}
update links;

// ---- emails (records only, nothing is sent)
List<EmailMessage> emails = new List<EmailMessage>();
for (Object[] m : mails) {
    String key = (String) m[0];
    if (!caseByKey.containsKey(key)) {
        continue;
    }
    Case c = caseByKey.get(key);
    Account a = null;
    for (Account candidate : customer.values()) {
        if (candidate.Id == c.AccountId) {
            a = candidate;
        }
    }
    Boolean incoming = (Boolean) m[1];
    String body = (String) m[4];
    String name = a.FirstName + ' ' + a.LastName;
    emails.add(new EmailMessage(ParentId = c.Id, Incoming = incoming, Status = incoming ? '1' : '3',
        FromAddress = incoming ? a.PersonEmail : SUPPORT, FromName = incoming ? name : 'WD Retail Care',
        ToAddress = incoming ? SUPPORT : a.PersonEmail, Subject = (String) m[3], TextBody = body,
        HtmlBody = '<p>' + body.escapeHtml4().replace('\n\n', '</p><p>').replace('\n', '<br>') + '</p>',
        MessageDate = (Datetime) m[2], CreatedDate = (Datetime) m[2]));
}
insert emails;

// ---- return record for Arjun's returned shoes
Order o5 = orderByKey.get('WDR-DEMO-O5');
if (o5 != null && [SELECT COUNT() FROM ReturnOrder WHERE OrderId = :o5.Id] == 0) {
    try {
        insert new ReturnOrder(OrderId = o5.Id, AccountId = customer.get('WDR-10023').Id, Status = 'Approved',
            Description = 'Jogflow 190.1 running shoes, size too small. Picked up 4 Nov 2026; refund Rs 3,699 processed 5 Nov 2026 (RFD-61904).',
            CreatedDate = Datetime.newInstanceGmt(2026, 11, 3, 6, 0, 0));
    } catch (Exception e) {
        System.debug(LoggingLevel.ERROR, 'RETURN ORDER skipped: ' + e.getMessage());
    }
}

for (Case c : [SELECT CaseNumber, External_ID__c, Status, OwnerId, Owner.Name FROM Case WHERE External_ID__c LIKE 'WDR-DEMO-C%' ORDER BY External_ID__c]) {
    System.debug(LoggingLevel.ERROR, 'CASE ' + c.External_ID__c + ' = ' + c.CaseNumber + ' ' + c.Status + ' owner ' + c.Owner.Name);
}
System.debug(LoggingLevel.ERROR, 'EMAILS ' + emails.size() + ' | queueables ' + Limits.getQueueableJobs() + ' | futures ' + Limits.getFutureCalls()
    + ' | email sends ' + Limits.getEmailInvocations() + ' | callouts ' + Limits.getCallouts());
