// WD Retail voice demo data, part 3: final states. Resolved history cases are closed with their resolution and
// rating; live cases get their story status; Origin becomes Email (they arrived by email).
// Run: sf apex run -o DecathlonAI -f scripts/voice-demo/demo-data-3-final-states.apex
Map<String, Case> byKey = new Map<String, Case>();
for (Case c : [SELECT Id, External_ID__c, demoRecommendations__c FROM Case WHERE External_ID__c LIKE 'WDR-DEMO-C%']) {
    byKey.put(c.External_ID__c, c);
}
List<Case> updates = new List<Case>();
updates.add(new Case(Id = byKey.get('WDR-DEMO-C-H1').Id, Origin = 'Email', Status = 'Closed', Root_Cause__c = 'Manufacturing Defect', Severity__c = 'Moderate',
    SDO_Service_Resolution__c = 'Verified the customer\'s photos: sole adhesive failure (manufacturing defect) within the quality guarantee. Free replacement HW100 UK 9 dispatched on 06 Sep 2026 with exchange pickup of the defective pair; customer confirmed receipt on 09 Sep 2026.',
    CSAT__c = 5, Customer_Happy_Code__c = 'Satisfied', Case_Feedback__c = 'Quick replacement, no need to pack the old pair.', demoRecommendations__c = null));
updates.add(new Case(Id = byKey.get('WDR-DEMO-C-H2').Id, Origin = 'Email', Status = 'Closed',
    SDO_Service_Resolution__c = 'Parcel held at the courier partner\'s Hoskote hub due to a sorting backlog. Escalated to the courier priority lane; delivered on 18 Sep 2026. Rs 99 delivery fee refunded as goodwill for the delay.',
    CSAT__c = 5, Customer_Happy_Code__c = 'Satisfied', Case_Feedback__c = 'Reached in time for the tournament.', demoRecommendations__c = null));
updates.add(new Case(Id = byKey.get('WDR-DEMO-C-H3').Id, Origin = 'Email', Status = 'Closed',
    SDO_Service_Resolution__c = 'Refund RFD-58213 (Rs 299) processed on 13 Sep 2026 and credited by the bank on 22 Sep 2026 (UTR 426512839012), shown as a "Reversal" entry in the customer\'s statement. Shared the UTR; customer confirmed receipt.',
    CSAT__c = 4, Customer_Happy_Code__c = 'Satisfied', demoRecommendations__c = null));
updates.add(new Case(Id = byKey.get('WDR-DEMO-C1').Id, Origin = 'Email', Status = 'Waiting on Customer', Severity__c = 'Moderate', demoRecommendations__c = null));
updates.add(new Case(Id = byKey.get('WDR-DEMO-C3').Id, Origin = 'Email', demoRecommendations__c = null));
updates.add(new Case(Id = byKey.get('WDR-DEMO-C5').Id, Origin = 'Email', Status = 'Escalated', Priority = 'High', demoRecommendations__c = null,
    Escalation_Reason__c = 'Refund RFD-61904 not credited after 7 business days; customer wants UTR'));
updates.add(new Case(Id = byKey.get('WDR-DEMO-C6').Id, Origin = 'Email', Status = 'New', demoRecommendations__c = null));
update updates;

for (Case c : [SELECT CaseNumber, External_ID__c, Status, Origin, Order_ID__c, Matched_Case_Id_c__c, Owner.Name FROM Case WHERE External_ID__c LIKE 'WDR-DEMO-C%' ORDER BY External_ID__c]) {
    System.debug(LoggingLevel.ERROR, 'CASE ' + c.External_ID__c + ' = ' + c.CaseNumber + ' | ' + c.Status + ' | ' + c.Origin + ' | order ' + c.Order_ID__c
        + ' | matched ' + (c.Matched_Case_Id_c__c != null) + ' | ' + c.Owner.Name);
}
System.debug(LoggingLevel.ERROR, 'SIDE EFFECTS queueables ' + Limits.getQueueableJobs() + ' futures ' + Limits.getFutureCalls() + ' email sends ' + Limits.getEmailInvocations());
