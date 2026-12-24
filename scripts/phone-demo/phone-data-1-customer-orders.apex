// WD Retail phone agent demo data: one customer (person account) on the tester's own mobile, with two orders.
// Separate keys (WDR-300xx, WDR-PHONE-*) from the website and care-team demos. Safe to run again: skips what exists.
// Run: sf apex run -o DecathlonAI -f scripts/phone-demo/phone-data-1-customer-orders.apex
String mobile = ''; // before the first run: the tester's own mobile, for example '+91 98123 45678'. Don't commit it.
Id personRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('PersonAccount').getRecordTypeId();
Id pricebookId = [SELECT Id FROM Pricebook2 WHERE IsStandard = true LIMIT 1].Id;
String KALENJI = 'Kalenji Run One Men\'s Running Shoes';
String BACKPACK = 'Quechua Nature Hiking Backpack';
Map<String, PricebookEntry> entries = new Map<String, PricebookEntry>();
for (PricebookEntry e : [SELECT Id, Product2.Name, UnitPrice FROM PricebookEntry WHERE Pricebook2Id = :pricebookId AND IsActive = true
        AND Product2.Name IN (:KALENJI, :BACKPACK) ORDER BY CreatedDate]) {
    if (!entries.containsKey(e.Product2.Name)) { entries.put(e.Product2.Name, e); }
}
if (entries.size() != 2) { throw new IllegalArgumentException('A product has no active standard price'); }

if ([SELECT COUNT() FROM Account WHERE AccountNumber = 'WDR-30001'] == 0) {
    if (mobile == '') { throw new IllegalArgumentException('Fill in the mobile number at the top of this script'); }
    insert new Account(RecordTypeId = personRt, FirstName = 'Kishor', LastName = 'Goswami', AccountNumber = 'WDR-30001',
        PersonMobilePhone = mobile, PersonEmail = 'kishor.goswami.wdr@example.com', PersonMailingStreet = '12, Demo Street',
        PersonMailingCity = 'Mumbai', PersonMailingState = 'Maharashtra', PersonMailingPostalCode = '400001', PersonMailingCountry = 'India',
        Tier__c = 'A', Type = 'Person', Description = 'WD Retail phone agent demo customer (Exotel calls).');
}
Account a = [SELECT Id, PersonContactId FROM Account WHERE AccountNumber = 'WDR-30001'];
if ([SELECT COUNT() FROM Order WHERE External_ID__c LIKE 'WDR-PHONE-O%'] == 0) {
    Order shoes = new Order(AccountId = a.Id, BillToContactId = a.PersonContactId, ShipToContactId = a.PersonContactId,
        EffectiveDate = Date.newInstance(2026, 12, 15), Status = 'Draft', Pricebook2Id = pricebookId, External_ID__c = 'WDR-PHONE-O1', Type = 'Online');
    Order bag = new Order(AccountId = a.Id, BillToContactId = a.PersonContactId, ShipToContactId = a.PersonContactId,
        EffectiveDate = Date.newInstance(2026, 12, 18), Status = 'Draft', Pricebook2Id = pricebookId, External_ID__c = 'WDR-PHONE-O2', Type = 'Online');
    insert new List<Order>{ shoes, bag };
    insert new List<OrderItem>{
        new OrderItem(OrderId = shoes.Id, PricebookEntryId = entries.get(KALENJI).Id, Quantity = 1, UnitPrice = entries.get(KALENJI).UnitPrice),
        new OrderItem(OrderId = bag.Id, PricebookEntryId = entries.get(BACKPACK).Id, Quantity = 1, UnitPrice = entries.get(BACKPACK).UnitPrice)
    };
    shoes.Status = 'Delivered';
    bag.Status = 'Activated';
    update new List<Order>{ shoes, bag };
}
for (Order o : [SELECT External_ID__c, OrderNumber, Status, EffectiveDate, TotalAmount, Account.Name FROM Order WHERE External_ID__c LIKE 'WDR-PHONE-O%' ORDER BY External_ID__c]) {
    System.debug(LoggingLevel.ERROR, 'OUT ' + o.External_ID__c + ' = ' + o.OrderNumber + ' ' + o.Status + ' ' + o.EffectiveDate + ' ' + o.TotalAmount + ' ' + o.Account.Name);
}
