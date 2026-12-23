# Change log

## 2026-12-22 — P0 backup and persistence integration
- Wired `main.dart` to `ProjectArchive` for v2 full-project ZIP export/restore.
- Packaged imported layer files and geotagged photo files/sidecars; missing
  referenced files now fail backup instead of silently producing an incomplete
  archive.
- Restored points, tracks, attributes, marker colors/icons, imported layer
  registry, recorded features, photos, project settings and calibration values.
- Kept legacy `mfplus-project-v1` JSON point/track import compatibility.
- Serialized point/track writes with project-bound snapshots and monotonic
  revisions.
- Reworked imported-layer persistence as a serialized dirty-loop and surfaced
  failures.
- Fixed literal `\\n` tokens in `lib/nmea.dart` that caused the reported
  Flutter 3.24.5 compiler errors.
