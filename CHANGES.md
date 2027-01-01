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


## 2027-01-01 — Step 4 Area / COGO accuracy hardening
- Unified COGO plot ground-area reporting with the shared UTM centroid-scale
  correction used by map area calculations; removed perimeter-average scale
  squaring from COGO plot area totals and cuts.
- Added defensive ring normalization and simple-boundary validation for COGO
  plots, including duplicate closing/consecutive vertices and self-touching or
  self-crossing boundary rejection.
- Stabilized UTM shoelace area arithmetic by translating coordinates to a local
  origin; guarded invalid geographic/readout values and non-finite COGO area
  inputs.
- Preserved Kattha/Dhur/Dismil inputs across COGO page reopen and enforced the
  displayed Dhur range.
- Added COGO geometry and unit regression tests.
