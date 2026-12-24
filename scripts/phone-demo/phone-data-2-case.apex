// A complaint with the order number missing, so the phone agent has a reason to call the customer back.
// Run: sf apex run -o DecathlonAI -f scripts/phone-demo/phone-data-2-case.apex   (adds a new case each time)
Contact c = [SELECT Id, AccountId, Name, MobilePhone FROM Contact WHERE Account.AccountNumber = 'WDR-30001'];
Case k = WDR_VoiceService.buildCase(c, WDR_VoiceService.categoryOf('damaged_or_defective'), 'Running shoe sole torn off within days of delivery',
    'The sole of the running shoes came off within three days. The customer did not have the order number.', null, null, 'Negative');
k.Description = 'Phone agent demo case. The sole of the running shoes came off within three days. The customer did not have the order number.';
insert k;
System.debug(LoggingLevel.ERROR, 'OUT case ' + [SELECT CaseNumber FROM Case WHERE Id = :k.Id].CaseNumber);
