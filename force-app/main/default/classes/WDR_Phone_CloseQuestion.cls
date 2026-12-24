/**
 * Phone agent action: Notes that a question or the whole outgoing call ends without an answer.
 * Thin wrapper; the logic and the safety checks are in WDR_PhoneService.
 */
public with sharing class WDR_Phone_CloseQuestion {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Phone Call Id' description='Id of this phone call.' required=true)
        public String phoneCallId;
        @InvocableVariable(label='Question Key' description='Key of the question, for not_available.')
        public String questionKey;
        @InvocableVariable(label='Reason' description='not_available, declined, wrong_person or call_later.' required=true)
        public String reason;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Saved' description='True when saved.')
        public Boolean saved;
        @InvocableVariable(label='Remaining' description='What is still to ask.')
        public String remaining;
        @InvocableVariable(label='Message' description='What to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Phone Close Question' description='Notes that a question or the whole outgoing call ends without an answer.' category='WD Retail Phone')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_PhoneService.AnswerResult r = WDR_PhoneService.closeQuestion(q.phoneCallId, q.questionKey, q.reason);
                a.saved = r.saved; a.remaining = r.remaining; a.message = r.message;
            } catch (WDR_PhoneService.PhoneException phoneError) {
                a.message = phoneError.getMessage();
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Phone_CloseQuestion: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again.';
            }
            responses.add(a);
        }
        return responses;
    }
}
