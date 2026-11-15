// Restores the demo contacts' MobilePhone values from before the WD Retail voice demo set-up (15 Nov 2026).
// Run: sf apex run -o DecathlonAI -f scripts/voice-demo/revert-demo-mobiles.apex
update new List<Contact>{
    new Contact(Id = '003aj00001VJ29uAAD', MobilePhone = '(261) 555-0188'), // Kishor Goswami
    new Contact(Id = '003aj00001YFtGDAA1', MobilePhone = null),             // Bharathi
    new Contact(Id = '003aj000023dGrlAAE', MobilePhone = null)              // Anjali Lachake
};
