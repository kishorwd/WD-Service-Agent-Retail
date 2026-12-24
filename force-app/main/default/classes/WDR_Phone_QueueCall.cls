/**
 * Flow action: queues a call to the case's customer when a required detail is missing.
 * Used by the WDR_Phone_Callback_* flows.
 */
public with sharing class WDR_Phone_QueueCall {

    /**
     * @param caseIds cases to check
     * @return what happened per case
     */
    @InvocableMethod(label='Queue Phone Agent Call' description='Queues a phone agent call when the case misses a detail.' category='WD Retail Phone')
    public static List<String> run(List<Id> caseIds) {
        List<String> results = new List<String>();
        for (Id caseId : caseIds) {
            results.add(WDR_PhoneService.queueCall(caseId, null, false).message);
        }
        return results;
    }
}
