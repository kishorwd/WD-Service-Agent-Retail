/**
 * Voice agent action: Adds information to, escalates, requests a call back on, or closes the verified customer request.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_UpdateCase {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Verification Id' description='Id of the caller verification.' required=true)
        public String verificationId;
        @InvocableVariable(label='Customer Id' description='Id of the chosen profile.' required=true)
        public String customerId;
        @InvocableVariable(label='Case Number' description='The case number.' required=true)
        public String caseNumber;
        @InvocableVariable(label='Action' description='add_info, escalate, callback or close.' required=true)
        public String action;
        @InvocableVariable(label='Customer Words' description='What the caller said: the information, the reason, or the confirmation.')
        public String customerWords;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Done' description='True when the change was saved.')
        public Boolean done;
        @InvocableVariable(label='Status' description='The case status now.')
        public String status;
        @InvocableVariable(label='Message' description='What to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Update Case' description='Adds information to, escalates, requests a call back on, or closes the verified customer request.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_VoiceService.UpdateResult r = WDR_VoiceService.updateCase(q.verificationId, q.customerId, q.caseNumber, q.action, q.customerWords, q.sessionKey);
                a.done = r.done; a.status = r.status; a.message = r.message;
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_UpdateCase: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}