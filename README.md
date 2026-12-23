# M.F PLUS — Flutter RTK GNSS Survey

## Toolchain
Use Flutter 3.24.5 / Dart 3 as pinned by `.github/workflows/build.yml`.

## Project backup and restore
Full-project backup/share uses a ZIP archive with `manifest.json` and the
`mfplus-project-v2` schema. It captures points, tracks, point attributes,
custom marker colors/icons, imported map-layer records, recorded geometry,
photo records, settings, calibration offsets and referenced layer/photo files.
Referenced files are packaged under `attachments/`; missing referenced files
cause backup failure rather than a misleading success.

The importer accepts the v2 ZIP archive and retains legacy
`mfplus-project-v1` JSON point/track import compatibility.

Point/track writes are serialized and bind each snapshot to the project active
when the snapshot was taken. Imported-layer persistence uses a serialized
dirty-loop so changes arriving during a write are saved in a follow-up pass.

## Validate before field deployment
Run:
```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze
flutter test
flutter build apk --release
```
Then validate the signed APK, LG290P USB/Bluetooth connections, NTRIP/RTCM
forwarding, RTK transitions, backup/restore, and known survey control points.
A source archive alone cannot certify survey accuracy.
