import 'dart:async';

import '../core/app_log.dart';
import '../features/subscriptions/subscription_controller.dart';
import '../features/sync/settings_sync.dart';
import '../features/update/app_update.dart';
import 'app_services.dart';

/// Tries again what failed elsewhere once a network test reaches the service
/// it failed at, so that a failure does not outlast the outage the test just
/// found over. Only what shows a failure is asked for again.
class NetworkRecovery {
  NetworkRecovery(this._services, {required this.recoverHome}) {
    _tests = _services.connectivity.reached.listen(_reached);
  }
  final AppServices _services;

  /// Loads the home page's feeds again when one failed.
  final void Function() recoverHome;
  late final StreamSubscription<String> _tests;

  Future<void> close() => _tests.cancel();

  void _reached(String target) {
    switch (target) {
      case 'bangumi-api' || 'bangumi-next' || 'bangumi-web':
        _bangumi();
      case 'bangumi-image':
        _services.cache.retryFailed('lain.bgm.tv');
      case 'melon-api':
        _melon();
      case 'github':
        if (_services.update.phase == UpdatePhase.failed) {
          unawaited(_services.update.retry());
        }
      case 'pikpak':
        _resumeTasks('pikpak');
        _services.subscriptions.recheckFailed(SubscriptionNeed.pikpak);
      case _ when target.startsWith('source:'):
        _source(target.substring('source:'.length));
    }
  }

  void _bangumi() {
    final personal = _services.personal;
    if (personal.pullError != null && !personal.syncing) {
      unawaited(personal.pull(force: true));
    }
    final resume = _services.resume;
    if (resume.unread.isNotEmpty) unawaited(resume.reload());
    _services.subscriptions.recheckFailed(SubscriptionNeed.bangumi);
  }

  void _melon() {
    recoverHome();
    final discovery = _services.discovery;
    if (discovery.calendarError != null) unawaited(discovery.loadCalendar());
    // The week loads its heat along.
    if (discovery.weekError != null) {
      unawaited(discovery.loadWeek());
    } else if (discovery.heatError != null) {
      unawaited(discovery.loadHeat());
    }
    if (_services.sources.updateIssue != null) {
      unawaited(
        _services.sources.refreshRules().catchError((Object _) {
          // Noted as the registry's updateIssue.
          return;
        }),
      );
    }
    if (_services.sync.status == SettingsSyncStatus.failed) {
      unawaited(_services.sync.syncNow());
    }
  }

  void _source(String id) {
    final sources = _services.sources;
    if (sources.errors.containsKey(id)) unawaited(sources.recheck(id));
    _resumeTasks(id);
    _services.subscriptions.recheckFailed(SubscriptionNeed.sites);
  }

  void _resumeTasks(String service) {
    final downloads = _services.downloads;
    for (final task in downloads.snapshot().tasks) {
      if (task.cutOffFrom != service) continue;
      unawaited(
        downloads.resume(task.id).onError<Object>((error, stack) {
          // The task stays listed as failed, with its own button to go on.
          appLog.ignored('继续「${task.title}」', error, stack);
        }),
      );
    }
  }
}
