/**
 * Voice agent action: Checks the OTP the caller read out.
 * Thin wrapper; the logic and the safety checks are in WDR_VoiceService.
 */
public with sharing class WDR_Voice_VerifyOtp {

    /** Action input. */
    public class Request {
        @InvocableVariable(label='Verification Id' description='Id of the caller verification.' required=true)
        public String verificationId;
        @InvocableVariable(label='OTP' description='The 6 digit OTP the caller said.' required=true)
        public String otp;
        @InvocableVariable(label='Session Key' description='Voice gateway session key.')
        public String sessionKey;
    }

    /** Action output. */
    public class Response {
        @InvocableVariable(label='Verified' description='True when the OTP matched.')
        public Boolean verified;
        @InvocableVariable(label='Locked' description='True after too many wrong OTPs.')
        public Boolean locked;
        @InvocableVariable(label='Attempts Left' description='Wrong attempts still allowed.')
        public Integer attemptsLeft;
        @InvocableVariable(label='Profile Count' description='Customer profiles on the mobile.')
        public Integer profileCount;
        @InvocableVariable(label='Customer Id' description='The profile, when only one.')
        public String customerId;
        @InvocableVariable(label='Customer Name' description='Name on the profile.')
        public String customerName;
        @InvocableVariable(label='Profile Choices' description='Profiles to choose from, when several.')
        public String profileChoices;
        @InvocableVariable(label='Message' description='What happened and what to say next.')
        public String message;
    }

    /**
     * @param requests one per agent call
     * @return results
     */
    @InvocableMethod(label='Voice Verify OTP' description='Checks the OTP the caller read out.' category='WD Retail Voice')
    public static List<Response> run(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request q : requests) {
            Response a = new Response();
            try {
                WDR_VoiceService.VerifyResult r = WDR_VoiceService.verifyOtp(q.verificationId, q.otp, q.sessionKey);
                a.verified = r.verified; a.locked = r.locked; a.attemptsLeft = r.attemptsLeft; a.profileCount = r.profileCount;
                a.customerId = r.customerId; a.customerName = r.customerName; a.profileChoices = r.profileChoices; a.message = r.message;
            } catch (WDR_VoiceService.VoiceException voiceError) {
                a.message = voiceError.getMessage();
            } catch (Exception unexpected) {
                System.debug(LoggingLevel.ERROR, 'WDR_Voice_VerifyOtp: ' + unexpected.getMessage() + ' ' + unexpected.getStackTraceString());
                a.message = 'That could not be completed just now. Apologise briefly and offer to try again or to log a request.';
            }
            responses.add(a);
        }
        return responses;
    }
}