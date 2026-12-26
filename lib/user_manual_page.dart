import 'package:flutter/material.dart';

class UserManualSheet extends StatelessWidget {
  const UserManualSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.90,
      minChildSize: 0.60,
      maxChildSize: 0.95,
      builder: (_, scrollCtrl) => Column(
        children: [
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            width: 42,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                const Icon(Icons.menu_book_outlined,
                    color: Color(0xFF38BDF8), size: 24),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'M.F PLUS — संपूर्ण यूज़र मैनुअल',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'हर बटन और फील्ड टूल की पूरी जानकारी',
                        style: TextStyle(color: Colors.white60, fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: Colors.white70),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
              children: const [
                _SectionTitle('1. मुख्य स्क्रीन और स्टेटस बार (Top Bar)'),
                _ManualCard(
                  title: 'Satellite & Fix Status (NO FIX / FLOAT / FIXED)',
                  body: '• ऊपर बाएँ स्टेटस बार पर टैप करके अपना डिवाइस कनेक्ट करें।\n'
                      '• NO FIX: अभी सटीक लोकेशन नहीं मिली है।\n'
                      '• FLOAT: सामान्य स्तर की लोकेशन चालू है।\n'
                      '• FIXED: सबसे उच्च सटीकता (सेंटीमीटर स्तर) तैयार है—खूंटी गाड़ने के लिए हमेशा FIXED का इंतजार करें।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'दाएँ तरफ़ के त्वरित बटन (Map Side Controls)',
                  body: '• My Location आइकन: नक्शे को तुरंत आपकी वर्तमान लाइव लोकेशन पर केंद्रित करता है।\n'
                      '• Layers आइकन: सैटेलाइट व्यू, सामान्य मैप और इम्पोर्ट किए गए नक्शे की पारदर्शिता (Opacity) नियंत्रित करता है।',
                ),
                SizedBox(height: 16),
                _SectionTitle('2. नीचे के 5 मुख्य बटन्स (Bottom Bar Guide)'),
                _ManualCard(
                  title: 'Measure (दूरी और जरीब-कड़ी नापना)',
                  body: '• इस बटन को दबाकर नक्शे पर किन्हीं भी दो या अधिक कोनों पर टैप करें।\n'
                      '• ऊपर की पट्टी में तुरंत कुल दूरी फीट (ft) के साथ-साथ जरीब और कड़ी (1 जरीब = 66 फीट = 100 कड़ी) में दिखेगी।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'Navigate (किसी भी कोने पर पहुँचना)',
                  body: '• सीधा नक्शे से: सामान्य व्यू में नक्शे को ज़ूम करके किसी भी प्लॉट के कोने पर टैप करें। पिन अपने आप कोने पर चिपक जाएगा और नीचे नीला Navigate बटन खुलेगा।\n'
                      '• सेव बिंदु से: नीचे Navigate बटन दबाकर अपनी सूची में से कोई भी बिंदु चुनें।\n'
                      '• नेविगेशन शुरू होते ही आपकी लाइव लोकेशन से कोने तक सियान लाइन, दिशा तीर और North/South/East/West दूरी दिखेगी।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'Mark Pt (बीच का मुख्य बटन — खूंटी/बिंदु सेव करना)',
                  body: '• जहां आप खड़े हैं, उस सटीक लोकेशन को नाम और टिप्पणी के साथ प्रोजेक्ट में सुरक्षित करने के लिए इस बटन को दबाएं।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'Files (नक्शा खोलना और Align Map करना)',
                  body: '• यहाँ से आप फोन से PDF, CAD/DXF या फोटो नक्शा खोल सकते हैं।\n'
                      '• Align Map (नक्शा बैठाना): इम्पोर्ट किए गए नक्शे के कम से कम 2 या अधिक कोनों को चुनकर उन्हें सैटेलाइट मैप के वास्तविक कोनों से मिलाएं।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'Tools (सभी सर्वे और गणना टूल्स)',
                  body: '• प्रोजेक्ट प्रबंधन, प्लॉट बंटवारा, रकबा रिकॉर्डिंग, और ज़मीन कैलकुलेटर खोलने के लिए इस बटन का उपयोग करें।',
                ),
                SizedBox(height: 16),
                _SectionTitle('3. Tools मेन्यू के हर विकल्प का विवरण'),
                _ManualCard(
                  title: 'New Project / Projects / Saved Pts / Export / Share',
                  body: '• New Project: नए गाँव या मौजा के लिए नया प्रोजेक्ट बनाएं।\n'
                      '• Projects: पुराने प्रोजेक्ट खोलें या बदलाव रोकने के लिए Lock करें।\n'
                      '• Saved Pts: सेव किए गए सभी बिंदुओं की सूची देखें।\n'
                      '• Export & Share: डेटा को CAD (DXF), KML, CSV या PDF में सेव करें और व्हाट्सएप पर भेजें।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'Plot Partition / Line Guide / Record Area/Line',
                  body: '• Plot Partition: किसी खेत या प्लॉट को बराबर या निश्चित रकबे (कट्ठा/डिसमिल) में बाँटने के लिए।\n'
                      '• Line Guide: दो कोनों के बीच की बिल्कुल सीधी मेड़ पर चलने और खूंटी गाड़ने के लिए।\n'
                      '• Record Area/Line: पैदल चलकर या कोनों पर टैप करके खेत की सीमा बनाने के लिए—कुल रकबा तुरंत बिघा, कट्ठा, धुर, धुरकी, डिसमिल और एकड़ में दिखेगा।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'Area Calculator / 90° Corner / 2-Dist Point',
                  body: '• Area Calculator: वर्ग फीट, वर्ग मीटर या डिसमिल को बिहार के कट्ठा, धुर, धुरकी और बिघा में बदलने के लिए।\n'
                      '• 90° Corner: दो ज्ञात कोनों (A और B) से 90 डिग्री समकोण पर तीसरा या चौथा कोना निकालने के लिए।\n'
                      '• 2-Dist Point: दो बिंदुओं से निश्चित दूरी काटकर नया कोना निकालने के लिए।',
                ),
                SizedBox(height: 10),
                _ManualCard(
                  title: 'Add Point / Snap ON-OFF / Zoom All / Advanced Setup',
                  body: '• Add Point & Undo Move: नक्शे पर नया बिंदु जोड़ने या खिसकाया बिंदु वापस लाने के लिए।\n'
                      '• Snap ON/OFF: कोनों पर चुंबक की तरह चिपकने की सुविधा चालू/बंद करने के लिए।\n'
                      '• GNSS Setup / Auto-Topo / Track Log / Field Photo: औसत रीडिंग, चलते समय ऑटो-पॉइंट रिकॉर्डिंग और लोकेशन फोटो के लिए।',
                ),
                SizedBox(height: 16),
                _SectionTitle('4. बिहार सर्वे मानक पैमाना (Reference)'),
                _ManualCard(
                  title: 'जरीब, कड़ी और कट्ठा तालिका',
                  body: '• 1 जरीब = 66 फीट = 100 कड़ी\n'
                      '• 1 कड़ी = 0.66 फीट (7.92 इंच)\n'
                      '• 1 कट्ठा = 4.366 डिसमिल = 1901.83 वर्ग फीट\n'
                      '• 1 बिघा = 20 कट्ठा | 1 कट्ठा = 20 धुर | 1 धुर = 20 धुरकी',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  const _SectionTitle(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 2),
      child: Text(
        title,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _ManualCard extends StatelessWidget {
  final String title;
  final String body;
  const _ManualCard({required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xFF131D2B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Color(0xFF38BDF8),
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            body,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}
