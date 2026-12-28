# Privacy Policy for M.F PLUS

**Effective Date:** December 25, 2026  
**Developer:** Faizan Tech  
**Application Name:** M.F PLUS (`com.mfplus.survey.survey_app`)

## 1. Overview
**M.F PLUS** is a professional GNSS/RTK land surveying, mapping, and area calculation application. We respect your privacy and are committed to protecting your personal and survey data.

## 2. Information We Access and How We Use It
To provide accurate land surveying features, M.F PLUS requires access to the following device permissions:

* **Precise Location & Background Location (`ACCESS_FINE_LOCATION`, `FOREGROUND_SERVICE_LOCATION`):** Used strictly to display real-time GNSS/RTK coordinates, record boundary points, and maintain continuous positioning during active field surveys.
* **Bluetooth & USB Host (`BLUETOOTH_CONNECT`, `BLUETOOTH_SCAN`, `android.hardware.usb.host`):** Used solely to connect and communicate with external GNSS/RTK receivers and survey hardware.
* **Internet Access (`INTERNET`):** Used to load map tiles and connect to user-configured NTRIP/CORS correction servers.
* **Storage / File Access:** Used only when you explicitly import or export survey files (such as CSV, KML, DXF, or PDF reports) on your device.

## 3. Data Storage and Sharing
* **Local-First Storage:** All survey projects, coordinates, boundary measurements, and area calculations remain stored locally on your device.
* **No Data Selling or Third-Party Sharing:** We do **not** collect, sell, rent, or transmit your personal information or survey data to any external developer servers or advertising networks.
* **NTRIP/CORS Connections:** When connecting to an NTRIP caster, your approximate NMEA GGA position is sent only to the specific caster server you configure, strictly to receive RTK correction data.
* **Optional Cloud AI & Vision AI:** By default, M.F PLUS runs 100% offline. If you explicitly enable Cloud AI in Settings with your own API key and grant consent, selected survey summaries (such as point names, relative coordinates, GNSS/RTK status, or an active map viewport screenshot when using Vision AI) are transmitted only to your chosen AI provider (Google Gemini, Anthropic Claude, or OpenAI) to generate surveying assistance.

## 4. Children's Privacy
M.F PLUS is a professional utility tool intended for surveyors and land measurement professionals, and is not directed at children under the age of 13.

## 5. Changes to This Policy
We may update this Privacy Policy from time to time. Any changes will be posted on this page with an updated effective date.

## 6. Contact Us
If you have any questions regarding this Privacy Policy or the M.F PLUS app, please contact us via our official GitHub repository:  
https://github.com
