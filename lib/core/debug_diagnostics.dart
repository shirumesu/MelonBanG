import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:leak_tracker/leak_tracker.dart';

const _enableLeakTracking = bool.fromEnvironment(
  'MELON_LEAK_TRACKING',
  defaultValue: true,
);
const _collectLeakStacks = bool.fromEnvironment('MELON_LEAK_STACKS');
const _profileBuilds = bool.fromEnvironment('MELON_PROFILE_BUILDS');
const _profilePaints = bool.fromEnvironment('MELON_PROFILE_PAINTS');

var _memoryAllocationsWired = false;

void configureDebugDiagnostics() {
  if (!kDebugMode) return;

  if (_profileBuilds) {
    debugProfileBuildsEnabledUserWidgets = true;
  }
  if (_profilePaints) {
    debugProfilePaintsEnabled = true;
  }

  if (_enableLeakTracking && kFlutterMemoryAllocationsEnabled) {
    if (_collectLeakStacks) {
      LeakTracking.phase = const PhaseSettings(
        leakDiagnosticConfig: LeakDiagnosticConfig(
          collectStackTraceOnStart: true,
          collectStackTraceOnDisposal: true,
        ),
      );
    }
    LeakTracking.start(resetIfAlreadyStarted: true);
    if (!_memoryAllocationsWired) {
      _memoryAllocationsWired = true;
      FlutterMemoryAllocations.instance.addListener(
        (event) => LeakTracking.dispatchObjectEvent(event.toMap()),
      );
    }
  }
}
