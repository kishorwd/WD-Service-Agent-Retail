/**
 * Text helper for the phone agent.
 */
public with sharing class WDR_VoiceServiceText {

    /** The newest part of an email, without the quoted history. */
    public static String newestPart(String body) {
        String text = (body ?? '').replace('\r', '');
        for (String marker : new List<String>{ '\nOn ', '\nFrom:', '-----Original', '\n>', '________________' }) {
            Integer at = text.indexOf(marker);
            if (at > 40) {
                text = text.left(at);
            }
        }
        return text.normalizeSpace();
    }
}
