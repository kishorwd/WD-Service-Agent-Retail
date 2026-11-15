/**
 * Voice agent action: Chooses which customer profile on the verified mobile the caller means.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_SelectProfile {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Verification Id' description='Id of the caller verification.' required=true)
        public String verificationId;
        @InvocableVariable(label='Name Hint' description='The name the caller said.' required=true)
        public String nameHint;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Selected' description='True when exactly one profile matched.')
        public Boolean selected;
        @InvocableVariable(label='Customer Id' description='The chosen profile.')
        public String customerId;
        @InvocableVariable(label='Customer Name' description='Name on the profile.')
        public String customerName;
        @InvocableVariable(label='Message' description='What happened and what to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Select Profile' description='Chooses which customer profile on the verified mobile the caller means.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_VoiceService.SelectResult r = WDR_VoiceService.selectProfile(q.verificationId, q.nameHint, q.sessionKey);
                a.selected = r.selected; a.customerId = r.customerId; a.customerName = r.customerName; a.message = r.message;
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_SelectProfile: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}