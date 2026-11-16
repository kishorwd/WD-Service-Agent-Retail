// WD Retail voice demo data, part 1: three customers (person accounts) and their orders.
// Idempotent: skips customers whose AccountNumber already exists. Needs "Set Audit Fields" to backdate CreatedDate.
// Run: sf apex run -o DecathlonAI -f scripts/voice-demo/demo-data-1-accounts-orders.apex
Id personRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('PersonAccount').getRecordTypeId();
Id pricebookId = [SELECT Id FROM Pricebook2 WHERE IsStandard = true LIMIT 1].Id;

Map<String, Id> entryByProduct = new Map<String, Id>();
Map<String, Decimal> priceByProduct = new Map<String, Decimal>();
for (PricebookEntry e : [SELECT Id, Product2.Name, UnitPrice FROM PricebookEntry WHERE Pricebook2Id = :pricebookId AND IsActive = true ORDER BY CreatedDate]) {
    if (!entryByProduct.containsKey(e.Product2.Name)) {
        entryByProduct.put(e.Product2.Name, e.Id);
        priceByProduct.put(e.Product2.Name, e.UnitPrice);
    }
}
String JOGFLOW = 'Decathlon Running Shoes Jogflow 190.1 Men Cushioned';
String HW100 = 'HW100 Men\'s Walking Shoes';
String KALENJI = 'Kalenji Run One Men\'s Running Shoes';
String ARPENAZ = 'QUECHUA ARPENAZ 20 Men\'s Hiking Shoes';
String BACKPACK = 'Quechua Nature Hiking Backpack';
String BANDS = 'Training Bands Set Of 3 High Resistance';
String RACKET = 'Perfly Adult Badminton Racket BR100';

List<Map<String, Object>> customers = new List<Map<String, Object>>{
    new Map<String, Object>{ 'key' => 'WDR-10021', 'first' => 'Priya', 'last' => 'Nair', 'mobile' => '+91 98765 43210', 'email' => 'priya.nair.wdr@example.com',
        'city' => 'Bengaluru', 'state' => 'Karnataka', 'zip' => '560034', 'street' => '14, 5th Cross, Koramangala 4th Block', 'tier' => 'A', 'since' => Datetime.newInstanceGmt(2025, 3, 8, 6, 0, 0) },
    new Map<String, Object>{ 'key' => 'WDR-10022', 'first' => 'Rohan', 'last' => 'Mehta', 'mobile' => '+91 90123 45678', 'email' => 'rohan.mehta.wdr@example.com',
        'city' => 'Mumbai', 'state' => 'Maharashtra', 'zip' => '400076', 'street' => 'B-702, Lake Homes, Powai', 'tier' => 'B', 'since' => Datetime.newInstanceGmt(2024, 11, 20, 6, 0, 0) },
    new Map<String, Object>{ 'key' => 'WDR-10023', 'first' => 'Arjun', 'last' => 'Kulkarni', 'mobile' => '+91 93456 78012', 'email' => 'arjun.kulkarni.wdr@example.com',
        'city' => 'Pune', 'state' => 'Maharashtra', 'zip' => '411045', 'street' => '22, Sai Leela Society, Baner', 'tier' => 'B', 'since' => Datetime.newInstanceGmt(2025, 7, 2, 6, 0, 0) }
};

Set<String> existing = new Set<String>();
for (Account a : [SELECT AccountNumber FROM Account WHERE AccountNumber LIKE 'WDR-100%']) {
    existing.add(a.AccountNumber);
}
List<Account> accounts = new List<Account>();
for (Map<String, Object> c : customers) {
    if (existing.contains((String) c.get('key'))) {
        continue;
    }
    accounts.add(new Account(RecordTypeId = personRt, FirstName = (String) c.get('first'), LastName = (String) c.get('last'),
        AccountNumber = (String) c.get('key'), PersonMobilePhone = (String) c.get('mobile'), PersonEmail = (String) c.get('email'),
        PersonMailingStreet = (String) c.get('street'), PersonMailingCity = (String) c.get('city'), PersonMailingState = (String) c.get('state'),
        PersonMailingPostalCode = (String) c.get('zip'), PersonMailingCountry = 'India', Tier__c = (String) c.get('tier'), Type = 'Person',
        Description = 'WD Retail voice demo customer.', CreatedDate = (Datetime) c.get('since')));
}
insert accounts;

Map<String, Account> byKey = new Map<String, Account>();
for (Account a : [SELECT Id, AccountNumber, PersonContactId, Name FROM Account WHERE AccountNumber LIKE 'WDR-100%']) {
    byKey.put(a.AccountNumber, a);
}

// orders: key, customer, order date, final status, items (product, qty)
List<Object[]> orderSpecs = new List<Object[]>{
    new Object[]{ 'WDR-DEMO-O1', 'WDR-10021', Date.newInstance(2026, 11, 3), 'Delivered', new List<Object[]>{ new Object[]{ JOGFLOW, 1 }, new Object[]{ BANDS, 1 } } },
    new Object[]{ 'WDR-DEMO-O2', 'WDR-10021', Date.newInstance(2026, 9, 12), 'Delivered', new List<Object[]>{ new Object[]{ KALENJI, 1 }, new Object[]{ RACKET, 2 } } },
    new Object[]{ 'WDR-DEMO-O3', 'WDR-10022', Date.newInstance(2026, 11, 8), 'Activated', new List<Object[]>{ new Object[]{ ARPENAZ, 1 }, new Object[]{ BACKPACK, 1 } } },
    new Object[]{ 'WDR-DEMO-O4', 'WDR-10022', Date.newInstance(2026, 8, 14), 'Delivered', new List<Object[]>{ new Object[]{ HW100, 1 } } },
    new Object[]{ 'WDR-DEMO-O5', 'WDR-10023', Date.newInstance(2026, 10, 24), 'Delivered', new List<Object[]>{ new Object[]{ JOGFLOW, 1 }, new Object[]{ BANDS, 1 } } },
    new Object[]{ 'WDR-DEMO-O6', 'WDR-10023', Date.newInstance(2026, 9, 6), 'Delivered', new List<Object[]>{ new Object[]{ RACKET, 2 } } }
};
Set<String> existingOrders = new Set<String>();
for (Order o : [SELECT External_ID__c FROM Order WHERE External_ID__c LIKE 'WDR-DEMO-O%']) {
    existingOrders.add(o.External_ID__c);
}
List<Order> orders = new List<Order>();
Map<String, Object[]> specByKey = new Map<String, Object[]>();
for (Object[] spec : orderSpecs) {
    if (existingOrders.contains((String) spec[0])) {
        continue;
    }
    Account a = byKey.get((String) spec[1]);
    Date d = (Date) spec[2];
    specByKey.put((String) spec[0], spec);
    orders.add(new Order(AccountId = a.Id, BillToContactId = a.PersonContactId, ShipToContactId = a.PersonContactId, EffectiveDate = d,
        Status = 'Draft', Pricebook2Id = pricebookId, External_ID__c = (String) spec[0], Type = 'Online',
        CreatedDate = Datetime.newInstanceGmt(d.year(), d.month(), d.day(), 5, 30, 0)));
}
insert orders;
List<OrderItem> items = new List<OrderItem>();
for (Order o : orders) {
    for (Object[] item : (List<Object[]>) specByKey.get(o.External_ID__c)[4]) {
        String product = (String) item[0];
        items.add(new OrderItem(OrderId = o.Id, PricebookEntryId = entryByProduct.get(product), Quantity = (Integer) item[1], UnitPrice = priceByProduct.get(product)));
    }
}
insert items;
for (Order o : orders) {
    o.Status = (String) specByKey.get(o.External_ID__c)[3];
}
update orders;

for (Order o : [SELECT External_ID__c, OrderNumber, Status, TotalAmount, Account.Name FROM Order WHERE External_ID__c LIKE 'WDR-DEMO-O%' ORDER BY External_ID__c]) {
    System.debug(LoggingLevel.ERROR, 'ORDER ' + o.External_ID__c + ' = ' + o.OrderNumber + ' ' + o.Status + ' ' + o.TotalAmount + ' ' + o.Account.Name);
}
for (Account a : byKey.values()) {
    System.debug(LoggingLevel.ERROR, 'CUSTOMER ' + a.AccountNumber + ' = ' + a.Name + ' contact ' + a.PersonContactId);
}
