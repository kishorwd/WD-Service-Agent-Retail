/**
 * Voice agent action: Finds the customer profiles on the mobile and issues a one-time password.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_SendOtp {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Mobile Number' description='The 10 digit mobile number the caller said.' required=true)
        public String mobileNumber;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Sent' description='True when an OTP was issued.')
        public Boolean sent;
        @InvocableVariable(label='Verification Id' description='Id of the verification.')
        public String verificationId;
        @InvocableVariable(label='Masked Mobile' description='Mobile, last 4 digits only.')
        public String maskedMobile;
        @InvocableVariable(label='Message' description='What happened and what to ask next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Send OTP' description='Finds the customer profiles on the mobile and issues a one-time password.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_VoiceService.OtpResult r = WDR_VoiceService.sendOtp(q.mobileNumber, q.sessionKey);
                a.sent = r.sent; a.verificationId = r.verificationId; a.maskedMobile = r.maskedMobile; a.message = r.message;
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_SendOtp: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}