// Dry run of a voice-logged case: builds it exactly as the voice assistant does, inserts it, reports every side
// effect (async jobs, emails, callouts, work orders) and then throws, so nothing is committed.
// Run: sf apex run -o DecathlonAI -f scripts/voice-demo/dry-run-voice-case.apex   (the final "DRY RUN OK" error is expected)
Contact customer = [SELECT Id, Name, FirstName, Email, MobilePhone, MailingCity, AccountId, CreatedDate FROM Contact WHERE MobilePhone LIKE '%45678' LIMIT 1];
Order linked = [SELECT Id, OrderNumber FROM Order WHERE OrderNumber = '00000205' LIMIT 1];
Integer workOrdersBefore = [SELECT COUNT() FROM WorkOrder];
Case c = WDR_VoiceService.buildCase(customer, WDR_VoiceService.categoryOf('cancel_order'), 'Cancel order 00000205',
    'Dry run: please cancel my order', linked, null, 'Neutral');
insert c;
update new Case(Id = c.Id, Status = 'Escalated', Priority = 'High', Escalation_Reason__c = 'Dry run escalation');
insert new CaseComment(ParentId = c.Id, IsPublished = false, CommentBody = 'Dry run comment');
insert new Task(WhatId = c.Id, WhoId = customer.Id, Subject = 'Dry run call back', Status = 'Not Started', Priority = 'High');
Case saved = [SELECT CaseNumber, RecordType.DeveloperName, Status, Origin, Case_Category__c, Sub_Category__c FROM Case WHERE Id = :c.Id];
System.debug(LoggingLevel.ERROR, 'DRYRUN case=' + saved.CaseNumber + ' rt=' + saved.RecordType.DeveloperName + ' origin=' + saved.Origin
    + ' category=' + saved.Case_Category__c + ' / ' + saved.Sub_Category__c
    + ' | queueables=' + Limits.getQueueableJobs() + ' futures=' + Limits.getFutureCalls() + ' emails=' + Limits.getEmailInvocations()
    + ' callouts=' + Limits.getCallouts() + ' newWorkOrders=' + ([SELECT COUNT() FROM WorkOrder] - workOrdersBefore)
    + ' dml=' + Limits.getDmlStatements() + ' soql=' + Limits.getQueries());
throw new HandledException('DRY RUN OK: rolled back on purpose');
