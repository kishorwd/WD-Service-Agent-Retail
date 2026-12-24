/**
 * Behind the "Call customer with AI" action on a case. Works only for cases the user can edit.
 */
public with sharing class WDR_PhoneCallController {

    /** What the action shows before calling. */
    public class Preview {
        @AuraEnabled public List<String> questions = new List<String>();
        @AuraEnabled public List<PastCall> calls = new List<PastCall>();
    }

    /** One earlier call. */
    public class PastCall {
        @AuraEnabled public String name;
        @AuraEnabled public String status;
        @AuraEnabled public String outcome;
        @AuraEnabled public String createdOn;
    }

    /** What the AI would ask, and the latest outgoing calls of the case. */
    @AuraEnabled
    public static Preview preview(Id caseId) {
        requireAccess(caseId);
        Preview result = new Preview();
        Case c = [SELECT Id, Status, Case_Category__c, Sub_Category__c, Order__c, Order_ID__c, Product_Batch__c FROM Case WHERE Id = :caseId WITH SYSTEM_MODE];
        for (WDR_PhoneService.Question q : WDR_PhoneService.openQuestions(c)) {
            result.questions.add(q.ask);
        }
        for (WDR_Phone_Call__c call : [
            SELECT Name, WDR_Status__c, WDR_Outcome__c, CreatedDate FROM WDR_Phone_Call__c
            WHERE WDR_Case__c = :caseId AND WDR_Direction__c = 'Outbound' WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 3
        ]) {
            PastCall row = new PastCall();
            row.name = call.Name;
            row.status = call.WDR_Status__c;
            row.outcome = call.WDR_Outcome__c;
            row.createdOn = call.CreatedDate.format('dd MMM yyyy, h:mm a', WDR_VoiceService.TIME_ZONE);
            result.calls.add(row);
        }
        return result;
    }

    /** Queues the call. */
    @AuraEnabled
    public static WDR_PhoneService.QueueResult callCustomer(Id caseId, String question) {
        requireAccess(caseId);
        return WDR_PhoneService.queueCall(caseId, question, true);
    }

    private static void requireAccess(Id caseId) {
        List<UserRecordAccess> access = [SELECT RecordId, HasEditAccess FROM UserRecordAccess WHERE UserId = :UserInfo.getUserId() AND RecordId = :caseId];
        if (access.isEmpty() || !access[0].HasEditAccess) {
            throw new AuraHandledException('You need edit access to this case.');
        }
    }
}
