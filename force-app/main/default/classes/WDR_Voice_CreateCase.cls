/**
 * Voice agent action: Logs a new service request for the verified customer.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_CreateCase {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Verification Id' description='Id of the caller verification.' required=true)
        public String verificationId;
        @InvocableVariable(label='Customer Id' description='Id of the chosen profile.' required=true)
        public String customerId;
        @InvocableVariable(label='Category' description='One request key.' required=true)
        public String category;
        @InvocableVariable(label='Issue Summary' description='One-line subject in English.' required=true)
        public String issueSummary;
        @InvocableVariable(label='Customer Words' description='The problem in the caller words.' required=true)
        public String customerWords;
        @InvocableVariable(label='Order Number' description='Related order number, if any.')
        public String orderNumber;
        @InvocableVariable(label='Batch Code' description='Batch code printed on the pack, if given.')
        public String batchCode;
        @InvocableVariable(label='Sentiment' description='Positive, Neutral, Negative, Frustrated or Urgent.')
        public String sentiment;
        @InvocableVariable(label='Allow Duplicate' description='True only if the caller insists on a second request for the same issue.')
        public Boolean allowDuplicate;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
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
    @InvocableMethod(label='Voice Create Case' description='Logs a new service request for the verified customer.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_VoiceService.CaseResult r = WDR_VoiceService.createCase(q.verificationId, q.customerId, q.category, q.issueSummary, q.customerWords,
                    q.orderNumber, q.batchCode, q.sentiment, q.allowDuplicate, q.sessionKey);
                a.created = r.created; a.duplicate = r.duplicate; a.caseNumber = r.caseNumber; a.message = r.message;
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_CreateCase: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}