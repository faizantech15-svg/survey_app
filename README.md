# Survey App v1 (SurPad-style)

## Build
1. Install Flutter SDK + Android Studio.
2. `flutter create survey_app` (new folder), then copy `pubspec.yaml` and `lib/` over it.
3. `flutter pub get`
4. Edit `android/app/src/main/AndroidManifest.xml`, add inside <manifest>:
   <uses-permission android:name="android.permission.BLUETOOTH_CONNECT"/>
   <uses-permission android:name="android.permission.BLUETOOTH_SCAN"/>
   <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30"/>
   <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30"/>
   <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
   <uses-permission android:name="android.permission.INTERNET"/>
5. In `android/app/build.gradle` set `minSdkVersion 21` (or flutter.minSdkVersion).
6. Phone se pehle HC-05 ko Android Bluetooth settings me pair karo, phir `flutter run` / `flutter build apk`.

## Features v1
Bluetooth Classic (SPP) connect, GGA parse (fix/sats/HDOP), NTRIP client (RTCM -> receiver, GGA har 5s), point save, CSV export.

## v1.1: File import + map (Map tab)
- Import: jpg / png / pdf (page 1) / ASCII dxf (LINE, POLYLINE, LWPOLYLINE, CIRCLE, ARC, POINT)
- Tap map -> "Save tapped" point; "Record GNSS" tab Bluetooth fix se UTM E/N me point save (UTM zone field, northern hemisphere)
- Image/PDF: "Calibrate" se 2 points ke real E/N daalo (uniform scale + rotation)
- DXF coordinates seedhe DXF units me; GNSS marker tabhi sahi jagah dikhega jab DXF UTM (m) me ho
- Export: map_points.csv (name,E,N,source)
- Extra Android: minSdkVersion 21+ (pdfx ke liye)

## v2.5 additions
- Rubber-Band: new modes "Uploaded File Points" (tap-snap, max 5) and "Auto 5 Nearest File Points (Live)".
- Plot Area (Dismil): survey-tools menu -> tap inside any closed plot of the uploaded file -> instant Dismil / Katha / m2 / sq.ft.
