// Queues a call-back for the phone demo customer's newest open case that has no order linked.
// Run: sf apex run -o DecathlonAI -f scripts/phone-demo/phone-queue-callback.apex
Case k = [SELECT Id, CaseNumber FROM Case WHERE Account.AccountNumber = 'WDR-30001' AND IsClosed = false AND Order__c = null ORDER BY CreatedDate DESC LIMIT 1];
WDR_PhoneService.QueueResult r = WDR_PhoneService.queueCall(k.Id, null, true);
System.debug(LoggingLevel.ERROR, 'OUT ' + k.CaseNumber + ' queued=' + r.queued + ' ' + r.message);
