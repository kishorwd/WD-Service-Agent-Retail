// WD Retail phone agent demo data: second test customer (person account) with one delivered order. Safe to run again.
// Run: sf apex run -o DecathlonAI -f scripts/phone-demo/phone-data-3-bhushan.apex
String mobile = ''; // before the first run: the tester's own mobile, for example '+91 98123 45678'. Don't commit it.
Id personRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('PersonAccount').getRecordTypeId();
PricebookEntry shoe = [SELECT Id, UnitPrice, Pricebook2Id FROM PricebookEntry WHERE Pricebook2.IsStandard = true AND IsActive = true
    AND Product2.Name = 'HW100 Men\'s Walking Shoes' ORDER BY CreatedDate LIMIT 1];
if ([SELECT COUNT() FROM Account WHERE AccountNumber = 'WDR-30002'] == 0) {
    if (mobile == '') { throw new IllegalArgumentException('Fill in the mobile number at the top of this script'); }
    insert new Account(RecordTypeId = personRt, LastName = 'Bhushan', AccountNumber = 'WDR-30002', PersonMobilePhone = mobile,
        PersonEmail = 'bhushan.wdr@example.com', PersonMailingStreet = '14, Demo Street', PersonMailingCity = 'Pune',
        PersonMailingState = 'Maharashtra', PersonMailingPostalCode = '411001', PersonMailingCountry = 'India', Tier__c = 'A', Type = 'Person',
        Description = 'WD Retail phone agent demo customer (Exotel calls).');
}
Account a = [SELECT Id, PersonContactId FROM Account WHERE AccountNumber = 'WDR-30002'];
if ([SELECT COUNT() FROM Order WHERE External_ID__c = 'WDR-PHONE-O3'] == 0) {
    Order o = new Order(AccountId = a.Id, BillToContactId = a.PersonContactId, ShipToContactId = a.PersonContactId,
        EffectiveDate = Date.newInstance(2026, 12, 16), Status = 'Draft', Pricebook2Id = shoe.Pricebook2Id, External_ID__c = 'WDR-PHONE-O3', Type = 'Online');
    insert o;
    insert new OrderItem(OrderId = o.Id, PricebookEntryId = shoe.Id, Quantity = 1, UnitPrice = shoe.UnitPrice);
    o.Status = 'Delivered';
    update o;
}
