import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'common.dart';

/// Mehrfachauswahl für Listen: Strg/Cmd+Klick einzeln, Umschalt+Klick Bereich, langes Drücken (Handy).
/// Ist in einer Liste etwas markiert, markiert ein einfacher Klick weiter statt zu bearbeiten.
mixin ListSelection<T extends StatefulWidget> on State<T> {
  final Map<String, Set<String>> _sel = {};
  final Map<String, String> _anchor = {};

  bool get _modifierHeld {
    final k = HardwareKeyboard.instance;
    return k.isControlPressed || k.isMetaPressed || k.isShiftPressed;
  }

  void selTap(String list, List<String> orderedIds, String id, VoidCallback edit) {
    final sel = _sel.putIfAbsent(list, () => <String>{});
    if (!_modifierHeld && sel.isEmpty) { edit(); return; }
    setState(() {
      final anchor = _anchor[list];
      if (HardwareKeyboard.instance.isShiftPressed && anchor != null && orderedIds.contains(anchor)) {
        final a = orderedIds.indexOf(anchor), b = orderedIds.indexOf(id);
        for (var i = a < b ? a : b; i <= (a < b ? b : a); i++) { sel.add(orderedIds[i]); }
      } else if (!sel.remove(id)) {
        sel.add(id);
        _anchor[list] = id;
      }
    });
  }

  void selLongPress(String list, String id) => setState(() {
        final sel = _sel.putIfAbsent(list, () => <String>{});
        if (!sel.remove(id)) { sel.add(id); _anchor[list] = id; }
      });

  Set<String> selOf(String list) => _sel[list] ?? const {};

  void selClearAll() => _sel.clear();

  SelectionSummary? selSummary(String list, List<String> allIds, double Function(String id) amount, {double Function(String id)? open}) {
    final sel = selOf(list).where(allIds.contains).toList();
    if (sel.isEmpty) return null;
    return SelectionSummary(
      count: sel.length, total: allIds.length,
      sum: sel.fold<double>(0, (a, id) => a + amount(id)),
      open: open == null ? null : sel.fold<double>(0, (a, id) => a + open(id)),
      onClear: () => setState(() => _sel.remove(list)),
      onSelectAll: () => setState(() => _sel[list] = allIds.toSet()),
    );
  }
}
