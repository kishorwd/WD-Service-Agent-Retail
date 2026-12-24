/**
 * Phone agent action: Logs a new service request on a phone call.
 * Thin wrapper; the logic and the safety checks are in WDR_PhoneService.
 */
public with sharing class WDR_Phone_CreateCase {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Phone Call Id' description='Id of this phone call.' required=true)
        public String phoneCallId;
        @InvocableVariable(label='Customer Id' description='Id of the confirmed profile, if any.')
        public String customerId;
        @InvocableVariable(label='Category' description='One request key.' required=true)
        public String category;
        @InvocableVariable(label='Issue Summary' description='One-line subject in English.' required=true)
        public String issueSummary;
        @InvocableVariable(label='Customer Words' description='The problem in the caller words.' required=true)
        public String customerWords;
        @InvocableVariable(label='Caller Name' description='The name the caller gave.')
        public String callerName;
        @InvocableVariable(label='Order Number' description='Related order number, if any.')
        public String orderNumber;
        @InvocableVariable(label='Batch Code' description='Batch code printed on the pack, if given.')
        public String batchCode;
        @InvocableVariable(label='Sentiment' description='Positive, Neutral, Negative, Frustrated or Urgent.')
        public String sentiment;
        @InvocableVariable(label='Allow Duplicate' description='True only if the caller insists on a second request.')
        public Boolean allowDuplicate;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Created' description='True when logged.')
        public Boolean created;
        @InvocableVariable(label='Duplicate' description='True when an open request already covers it.')
        public Boolean duplicate;
        @InvocableVariable(label='Case Number' description='The new or existing case number.')
        public String caseNumber;
        @InvocableVariable(label='Message' description='What to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Phone Create Case' description='Logs a new service request on a phone call.' category='WD Retail Phone')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_VoiceService.CaseResult r = WDR_PhoneService.createCase(q.phoneCallId, String.isBlank(q.customerId) ? null : q.customerId, q.category, q.callerName,
                    q.issueSummary, q.customerWords, q.orderNumber, q.batchCode, q.sentiment, q.allowDuplicate);
                a.created = r.created; a.duplicate = r.duplicate; a.caseNumber = r.caseNumber; a.message = r.message;
            } catch (WDR_PhoneService.PhoneException phoneError) {
                a.message = phoneError.getMessage();
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Phone_CreateCase: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again.';
            }
            responses.add(a);
        }
        return responses;
    }
}
