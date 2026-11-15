/**
 * Voice agent action: Finds the WD Retail policy or process for a general question. No verification needed.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_SearchHelp {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Question' description='The question as a few English keywords.' required=true)
        public String question;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Found' description='True when an article matched.')
        public Boolean found;
        @InvocableVariable(label='Answer' description='Guidance to answer from.')
        public String answer;
        @InvocableVariable(label='Message' description='How to use the answer.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Search Help' description='Finds the WD Retail policy or process for a general question. No verification needed.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                a.answer = WDR_VoiceService.helpAnswer(q.question, q.sessionKey);
                a.found = String.isNotBlank(a.answer);
                a.message = a.found ? 'Answer from this guidance only, in one to three spoken sentences.' : 'No article matched. Say you do not have that information and offer to log a request.';
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_SearchHelp: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}