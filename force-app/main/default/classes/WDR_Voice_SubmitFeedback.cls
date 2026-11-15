/**
 * Voice agent action: Saves the caller rating of the help received, 1 to 5.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_SubmitFeedback {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Verification Id' description='Id of the caller verification.' required=true)
        public String verificationId;
        @InvocableVariable(label='Customer Id' description='Id of the chosen profile.' required=true)
        public String customerId;
        @InvocableVariable(label='Rating' description='1 to 5.' required=true)
        public Integer rating;
        @InvocableVariable(label='Comment' description='What the caller said about it.')
        public String comment;
        @InvocableVariable(label='Case Number' description='Case to attach it to, if named.')
        public String caseNumber;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Message' description='What to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Submit Feedback' description='Saves the caller rating of the help received, 1 to 5.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                a.message = WDR_VoiceService.submitFeedback(q.verificationId, q.customerId, q.rating, q.comment, q.caseNumber, q.sessionKey);
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_SubmitFeedback: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}