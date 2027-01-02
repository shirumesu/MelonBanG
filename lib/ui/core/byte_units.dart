import 'package:flutter/widgets.dart';

import '../../features/appearance/appearance.dart';

class ByteUnitsScope extends InheritedWidget {
  const ByteUnitsScope({super.key, required this.units, required super.child});
  final ByteUnits units;

  static ByteUnits of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ByteUnitsScope>()!.units;

  @override
  bool updateShouldNotify(ByteUnitsScope oldWidget) => units != oldWidget.units;
}
