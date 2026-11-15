/**
 * Copies the published knowledge articles into WDR_Voice_Article__c, which the WD Retail voice assistant answers
 * policy questions from. Needed because the agent's Einstein Agent User cannot read Knowledge.
 * Run as an admin after article changes:   WDR_VoiceArticleSync.sync();
 */
public with sharing class WDR_VoiceArticleSync {
    // rich-text answer fields on Knowledge__kav, joined in this order (blank ones skipped)
    private static final List<String> BODY_FIELDS = new List<String>{ 'KCSArticle_Resolution__c', 'FAQ_Answer__c', 'Chat_Answer__c' };
    private static final String LANGUAGE = 'en_US';

    /**
     * Upserts one copy per published article and deletes copies whose article is no longer published.
     * @return number of articles copied
     */
    public static Integer sync() {
        List<String> fields = new List<String>{ 'KnowledgeArticleId', 'ArticleNumber', 'Title', 'Summary' };
        fields.addAll(BODY_FIELDS);
        String soql = 'SELECT ' + String.join(fields, ', ') + ' FROM Knowledge__kav'
            + ' WHERE PublishStatus = \'Online\' AND Language = :LANGUAGE WITH USER_MODE LIMIT 500';
        List<WDR_Voice_Article__c> copies = new List<WDR_Voice_Article__c>();
        Set<String> live = new Set<String>();
        for (SObject article : Database.query(soql)) {
            List<String> parts = new List<String>();
            for (String field : BODY_FIELDS) {
                String value = (String) article.get(field);
                if (String.isNotBlank(value)) {
                    parts.add(plain(value));
                }
            }
            String articleId = (String) article.get('KnowledgeArticleId');
            String title = (String) article.get('Title');
            live.add(articleId);
            copies.add(new WDR_Voice_Article__c(
                Name = (title ?? (String) article.get('ArticleNumber')).left(80),
                WDR_Title__c = (title ?? '').left(255),
                WDR_Article_Id__c = articleId,
                WDR_Article_Number__c = (String) article.get('ArticleNumber'),
                WDR_Summary__c = ((String) article.get('Summary') ?? '').left(3000),
                WDR_Body__c = String.join(parts, ' ').left(32768),
                WDR_Synced_At__c = System.now()
            ));
        }
        upsert as user copies WDR_Article_Id__c;
        delete as user [SELECT Id FROM WDR_Voice_Article__c WHERE WDR_Article_Id__c NOT IN :live WITH USER_MODE];
        return copies.size();
    }

    @TestVisible
    private static String plain(String html) {
        return html == null ? '' : html.replaceAll('<br\\s*/?>', '. ').replaceAll('</(p|li|div|h[1-6])>', '. ').replaceAll('<[^>]+>', ' ')
            .unescapeHtml4().replaceAll('(\\.\\s*){2,}', '. ').normalizeSpace();
    }
}
