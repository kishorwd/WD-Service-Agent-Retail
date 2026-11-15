/**
 * Voice agent action: Checks from the order data whether it can be cancelled, returned or exchanged.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_CheckOrderOptions {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Verification Id' description='Id of the caller verification.' required=true)
        public String verificationId;
        @InvocableVariable(label='Customer Id' description='Id of the chosen profile.' required=true)
        public String customerId;
        @InvocableVariable(label='Order Number' description='The order number.' required=true)
        public String orderNumber;
        @InvocableVariable(label='Intent' description='cancel, return or exchange.' required=true)
        public String intent;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Eligible' description='True when the request is possible.')
        public Boolean eligible;
        @InvocableVariable(label='Summary' description='Facts to answer from.')
        public String summary;
        @InvocableVariable(label='Message' description='What to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Check Order Options' description='Checks from the order data whether it can be cancelled, returned or exchanged.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_VoiceService.OptionsResult r = WDR_VoiceService.orderOptions(q.verificationId, q.customerId, q.orderNumber, q.intent, q.sessionKey);
                a.eligible = r.eligible; a.summary = r.summary; a.message = r.message;
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_CheckOrderOptions: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}