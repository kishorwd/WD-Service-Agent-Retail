/**
 * Voice agent action: The verified customer profile at a glance: orders and requests.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_GetProfile {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Verification Id' description='Id of the caller verification.' required=true)
        public String verificationId;
        @InvocableVariable(label='Customer Id' description='Id of the chosen profile.' required=true)
        public String customerId;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Summary' description='Facts to answer from.')
        public String summary;
        @InvocableVariable(label='Message' description='Set when the data could not be read.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Get Profile' description='The verified customer profile at a glance: orders and requests.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                a.summary = WDR_VoiceService.profileSummary(q.verificationId, q.customerId, q.sessionKey);
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_GetProfile: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}