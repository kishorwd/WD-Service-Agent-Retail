/**
 * Phone agent action: Checks the name the caller said against the profiles on their number.
 * Thin wrapper; the logic and the safety checks are in WDR_PhoneService.
 */
public with sharing class WDR_Phone_ConfirmName {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Phone Call Id' description='Id of this phone call.' required=true)
        public String phoneCallId;
        @InvocableVariable(label='Name Said' description='The name the caller gave, in English letters.' required=true)
        public String nameSaid;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Confirmed' description='True when the name matches one profile.')
        public Boolean confirmed;
        @InvocableVariable(label='Other Person' description='True when the name is not the customer on this number.')
        public Boolean otherPerson;
        @InvocableVariable(label='Customer Id' description='The confirmed profile.')
        public String customerId;
        @InvocableVariable(label='Customer Name' description='Name on the confirmed profile.')
        public String customerName;
        @InvocableVariable(label='Message' description='What to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Phone Confirm Name' description='Checks the name the caller said against the profiles on their number.' category='WD Retail Phone')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_PhoneService.IdentityResult r = WDR_PhoneService.confirmName(q.phoneCallId, q.nameSaid);
                a.confirmed = r.confirmed; a.otherPerson = r.otherPerson; a.customerId = r.customerId; a.customerName = r.customerName; a.message = r.message;
            } catch (WDR_PhoneService.PhoneException phoneError) {
                a.message = phoneError.getMessage();
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Phone_ConfirmName: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again.';
            }
            responses.add(a);
        }
        return responses;
    }
}
