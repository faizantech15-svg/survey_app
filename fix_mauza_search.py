#!/usr/bin/env python3
"""Mauza search fix. Run from the project root: python fix_mauza_search.py"""
import pathlib, sys

edits = [
("lib/hybrid_khesra_ocr.dart",
"""        if (r == null) continue;
""",
"""        if (r == null) {
          // Keep a clear vector reading that ML Kit could not read at all,
          // marked as probable. A conflicting ML Kit reading still rejects it.
          final unread = (devNormal[i] ?? devFlipped[i]) == null &&
              (latinNormal[i] ?? latinFlipped[i]) == null;
          if (unread && h.confidence >= 0.5) {
            final p = _withDigits(h, h.digits);
            verified.add(VectorGlyphLocalHit(
              digits: p.digits,
              rawDigits: '${p.rawDigits} \u2248 probable',
              cx: p.cx,
              cy: p.cy,
              confidence: p.confidence,
              angleRad: p.angleRad,
              minX: h.minX,
              minY: h.minY,
              maxX: h.maxX,
              maxY: h.maxY,
            ));
          }
          continue;
        }
"""),
("lib/main.dart",
"""    void applyLoaded(List<KhesraMatch> loaded, {bool done = true}) {
      allKhesras = loaded;
""",
"""    void applyLoaded(List<KhesraMatch> loaded, {bool done = true}) {
      // Mauza ids can change between the fast and the verified index, so
      // keep the selected filter on the same place on the ground.
      LatLng? anchor;
      for (final k in allKhesras) {
        if (k.mauzaIndex == selectedMauza) {
          anchor = k.latLng;
          break;
        }
      }
      selectedMauza = null;
      if (anchor != null) {
        var best = double.infinity;
        for (final k in loaded) {
          final d = const Distance().distance(anchor, k.latLng);
          if (d < best) {
            best = d;
            selectedMauza = k.mauzaIndex;
          }
        }
      }
      allKhesras = loaded;
"""),
("lib/main.dart",
"""          final sortedMauzas = mauzaMap.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key));
""",
"""          final sortedMauzas = mauzaMap.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key));
          // Chip counts: matches for the typed number, else numbers indexed.
          final counted = query.text.trim().isEmpty
              ? allKhesras
              : KhesraSearchEngine.searchKhesra(allKhesras, query.text);
          final mauzaCounts = <int, int>{};
          for (final k in counted) {
            mauzaCounts[k.mauzaIndex] = (mauzaCounts[k.mauzaIndex] ?? 0) + 1;
          }
"""),
("lib/main.dart",
"""                              label: Text(entry.value),
""",
"""                              label: Text(
                                  '${entry.value} (${mauzaCounts[entry.key] ?? 0})'),
"""),
]
files = {}
for path, old, new in edits:
    text = files.get(path) or pathlib.Path(path).read_text(encoding="utf-8")
    if text.count(old) != 1:
        sys.exit(f"STOP: anchor not found exactly once in {path}; nothing changed")
    files[path] = text.replace(old, new)
for path, text in files.items():
    pathlib.Path(path).write_text(text, encoding="utf-8")
    print("patched", path)
