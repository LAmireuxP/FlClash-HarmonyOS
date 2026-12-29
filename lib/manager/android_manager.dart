import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/launch.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:fl_clash/plugins/service.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class AndroidManager extends ConsumerStatefulWidget {
  final Widget child;

  const AndroidManager({super.key, required this.child});

  @override
  ConsumerState<AndroidManager> createState() => _AndroidContainerState();
}

class _AndroidContainerState extends ConsumerState<AndroidManager>
    with ServiceListener {
  final Set<Completer<bool>> _initWaiters = {};

  @override
  void initState() {
    super.initState();
    ref.listenManual(appSettingProvider.select((state) => state.hidden), (
      prev,
      next,
    ) {
      app?.updateExcludeFromRecents(next);
    }, fireImmediately: true);
    ref.listenManual(appSettingProvider.select((state) => state.autoLaunch), (
      prev,
      next,
    ) {
      if (prev != next) {
        unawaited(autoLaunch?.updateStatus(next));
      }
    });
    ref.listenManual(loadedLocaleProvider, (prev, next) {
      if (prev != null && prev != next && !developerBuild) {
        app?.initShortcuts();
      }
    });
    ref.listenManual(sharedStateProvider, (prev, next) {
      if (prev != next) {
        debouncer.call(FunctionTag.saveSharedFile, () async {
          await preferences.saveShareState(ref.read(sharedStateProvider));
        }, duration: const Duration(seconds: 1));
        _syncServiceState(next);
      }
    });
    if (system.isOhos) {
      ref.listenManual(
        patchClashConfigProvider.select((state) => state.secret),
        (prev, next) {
          if (prev != next) {
            _syncServiceState(ref.read(sharedStateProvider));
          }
        },
        fireImmediately: true,
      );
      ref.listenManual(currentBrightnessProvider, (prev, next) {
        if (prev != next) {
          unawaited(app?.setSystemBarStyle(isDark: next == Brightness.dark));
        }
      }, fireImmediately: true);
    }
    ref.listenManual(
      appSettingProvider.select((state) => state.trafficStatistics),
      (_, next) => _setUsageRecording(next),
      fireImmediately: true,
    );
    ref.read(setupActionProvider.notifier).observeService();
    service?.addListener(this);
    app?.onPackagesChanged = _reloadPackages;
    if (system.isOhos) {
      app?.onShortcutAction = _handleShortcutAction;
      unawaited(_consumePendingShortcut());
    }
  }

  Future<void> _consumePendingShortcut() async {
    final action = await app?.takePendingShortcut();
    if (action != null && mounted) {
      await _handleShortcutAction(action);
    }
  }

  Future<bool> _waitForInitReady() async {
    if (ref.read(initProvider)) {
      return true;
    }
    final completer = Completer<bool>();
    _initWaiters.add(completer);
    final timer = Timer(const Duration(seconds: 15), () {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    });
    final sub = ref.listenManual(initProvider, (_, next) {
      if (next && !completer.isCompleted) {
        completer.complete(true);
      }
    });
    try {
      if (ref.read(initProvider) && !completer.isCompleted) {
        completer.complete(true);
      }
      return await completer.future;
    } finally {
      timer.cancel();
      sub.close();
      _initWaiters.remove(completer);
    }
  }

  Future<void> _handleShortcutAction(String action) async {
    if (!mounted) {
      return;
    }
    final setupAction = ref.read(setupActionProvider.notifier);
    switch (action) {
      case 'toggle_vpn':
        if (!await _waitForInitReady() || !mounted) {
          return;
        }
        final running = ref.read(isStartProvider);
        await globalState.safeRun(() => setupAction.setRunning(!running));
      case 'mode_rule':
        setupAction.changeMode(Mode.rule);
        unawaited(app?.tip(currentAppLocalizations.rule));
      case 'mode_global':
        setupAction.changeMode(Mode.global);
        unawaited(app?.tip(currentAppLocalizations.global));
      case 'mode_direct':
        setupAction.changeMode(Mode.direct);
        unawaited(app?.tip(currentAppLocalizations.direct));
    }
  }

  void _syncServiceState(SharedState state) {
    unawaited(
      service?.syncState(
            state,
            secret: ref.read(patchClashConfigProvider).secret,
            hostCredential: ref.read(hostCredentialProvider),
          ) ??
          Future.value(),
    );
  }

  /// What a close kept is stored once the service has answered it.
  void _setUsageRecording(bool on) {
    service?.setUsageRecording(on).then(
      (_) {
        if (mounted) {
          ref.read(usageActionProvider.notifier).collect();
        }
      },
      onError: (Object error) => commonPrint.log(
        'usage recording not switched: ${compactError(error)}',
        logLevel: LogLevel.warning,
      ),
    );
  }

  /// A reload reads every installed app's label, and a round of store updates
  /// reports each app on its own.
  void _reloadPackages() {
    if (ref.read(packagesProvider).isEmpty) {
      return;
    }
    debouncer.call(FunctionTag.reloadPackages, () async {
      if (mounted) {
        await ref.read(systemActionProvider.notifier).getPackages();
      }
    }, duration: const Duration(seconds: 2));
  }

  @override
  void dispose() {
    for (final waiter in _initWaiters.toList()) {
      if (!waiter.isCompleted) {
        waiter.complete(false);
      }
    }
    _initWaiters.clear();
    debouncer.cancel(FunctionTag.reloadPackages);
    if (app?.onPackagesChanged == _reloadPackages) {
      app?.onPackagesChanged = null;
    }
    if (app?.onShortcutAction == _handleShortcutAction) {
      app?.onShortcutAction = null;
    }
    service?.removeListener(this);
    super.dispose();
  }

  /// An app that is away stores what has piled up when it is back.
  @override
  void onUsageKept() {
    if (ref.read(appVisibleProvider)) {
      unawaited(ref.read(usageActionProvider.notifier).storeKept());
    }
    super.onUsageKept();
  }

  @override
  Future<bool> onServiceStart() async {
    final taken = await ref
        .read(setupActionProvider.notifier)
        .takeServiceStart();
    if (taken) unawaited(app?.tip(currentAppLocalizations.startVpn));
    return taken;
  }

  @override
  void onServiceStopped(int revision, [int? control]) {
    unawaited(
      ref
          .read(setupActionProvider.notifier)
          .resetTrafficOnServiceStop(revision, control),
    );
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
