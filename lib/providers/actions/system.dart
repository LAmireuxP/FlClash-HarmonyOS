part of '../action.dart';

List<Package> _mergePackages(List<Package> current, List<Package> incoming) {
  final byName = {for (final package in current) package.packageName: package};
  final order = [for (final package in current) package.packageName];
  for (final package in incoming) {
    if (!byName.containsKey(package.packageName)) {
      order.add(package.packageName);
    }
    byName[package.packageName] = package;
  }
  return [for (final name in order) byName[name]!];
}

@Riverpod(keepAlive: true)
class SystemAction extends _$SystemAction {
  CoreController get _core => ref.read(coreHandlerProvider);

  SystemExitCoordinator? _exitCoordinator;

  @override
  void build() {}

  bool get usesPackagePicker => system.isOhos;

  bool get requiresInstalledAppsPermission => !system.isOhos;

  bool get supportsChinaPackageNames => !system.isOhos;

  Future<List<Package>> getPackages() async {
    final packages = await app?.getPackages() ?? [];
    if (!listEquals(packages, ref.read(packagesProvider))) {
      ref.read(packagesProvider.notifier).value = packages;
    }
    return ref.read(packagesProvider);
  }

  Future<List<Package>> requestPackages() async =>
      await app?.selectPackages() ?? const [];

  Future<List<Package>> selectPackages() async {
    final selected = await requestPackages();
    if (selected.isEmpty) {
      return const [];
    }
    final current = ref.read(packagesProvider);
    final merged = _mergePackages(current, selected);
    if (!listEquals(merged, current)) {
      ref.read(packagesProvider.notifier).value = merged;
    }
    await cachePackageLabels(selected);
    return selected;
  }

  Future<void> cachePackageLabels(Iterable<Package> packages) async {
    final stored = await preferences.getPackageLabels();
    final next = {...stored};
    for (final package in packages) {
      final label = package.label;
      if (label.isEmpty) {
        continue;
      }
      next[package.packageName] = label;
    }
    if (!mapEquals(next, stored)) {
      await preferences.savePackageLabels(next);
    }
  }

  Future<void> hydratePackages(Iterable<String> packageNames) async {
    final labels = await preferences.getPackageLabels();
    final current = ref.read(packagesProvider);
    final known = {for (final package in current) package.packageName};
    final names = {...labels.keys, ...packageNames};
    final added = <Package>[];
    for (final name in names) {
      if (name.isEmpty || known.contains(name)) {
        continue;
      }
      added.add(
        Package(
          packageName: name,
          label: labels[name] ?? name,
          system: false,
          internet: true,
          lastUpdateTime: 0,
        ),
      );
    }
    if (added.isEmpty) {
      return;
    }
    ref.read(packagesProvider.notifier).value = [...current, ...added];
    await cachePackageLabels(current);
  }

  Future<List<String>> getChinaPackageNames() async {
    return await app?.getChinaPackageNames() ?? [];
  }

  Future<bool> isInstalledAppsPermissionGranted() async {
    return await app?.isInstalledAppsPermissionGranted() ?? true;
  }

  Future<bool> requestInstalledAppsPermission() async {
    return await app?.requestInstalledAppsPermission() ?? false;
  }

  Future<bool> requestLocalNetworkPermission() async {
    return await app?.requestLocalNetworkPermission() ?? true;
  }

  Future<bool?> openAppSettings() async {
    return app?.openAppSettings();
  }

  Future<bool?> openCertificateSettings({bool userCredentials = false}) async {
    return app?.openCertificateSettings(userCredentials: userCredentials);
  }

  Future<bool> openSystemSettings(String target) async {
    return await app?.openSystemSettings(target) ?? false;
  }

  Future<String?> scanQrCode() async {
    return app?.scanQrCode();
  }

  Future<bool> shareText({
    required String text,
    String? title,
    String? description,
    bool isUrl = false,
  }) async {
    return await app?.shareText(
          text: text,
          title: title,
          description: description,
          isUrl: isUrl,
        ) ??
        false;
  }

  Future<bool> shareFile({required String path, String? title}) async {
    return await app?.shareFile(path: path, title: title) ?? false;
  }

  Future<void> handleExit([bool needSave = true]) {
    ref.read(runClockProvider.notifier).endFeedForExit();
    final coordinator = _exitCoordinator ??= SystemExitCoordinator(
      watchdogDuration: exitWatchdogDuration,
      // sing-box's FatalStopTimeout, which bounds its whole close, the system
      // proxy reset included.
      restoreDeadline: const Duration(seconds: 10),
      restoreSystemProxy: restoreSystemProxy,
      closeWindow: closeWindow,
      closeCore: closeCore,
      exitApplication: exitApplication,
    );
    return coordinator.exit(cleanup: () => cleanupExitResources(needSave));
  }

  @protected
  Duration get exitWatchdogDuration => const Duration(seconds: 3);

  @protected
  Future<void> cleanupExitResources(bool needSave) async {
    final saveOperation = needSave ? _savePreferencesSafely() : null;
    final tray = trayPort;
    if (tray != null) {
      await tray.shutdown().onError<Object>((error, stackTrace) {
        commonPrint.log(
          'Tray shutdown failed: ${compactError(error)}',
          logLevel: LogLevel.error,
        );
      });
    }
    await Future.wait([?saveOperation, bootGuard.markClosed()]);
  }

  @protected
  Future<void> restoreSystemProxy() async {
    await systemProxyQueue?.close();
  }

  Future<void> _savePreferencesSafely() async {
    try {
      await savePreferences();
    } catch (error) {
      commonPrint.log(
        'Preferences save failed: ${compactError(error)}',
        logLevel: LogLevel.error,
      );
    }
  }

  @protected
  Future<void> savePreferences() async {
    final port = windowPort;
    if (port != null) {
      try {
        final current = ref.read(windowSettingProvider);
        final geometry = await port.captureNormalGeometry(current);
        if (geometry != null) {
          ref.read(windowSettingProvider.notifier).value = geometry;
        }
      } catch (error) {
        commonPrint.log(
          'Window geometry capture failed: ${compactError(error)}',
          logLevel: LogLevel.warning,
        );
      }
    }
    await preferences.saveConfig(ref.read(configProvider));
  }

  @protected
  Future<void> closeWindow() async {
    await windowPort?.close();
  }

  @protected
  Future<void> closeCore() async {
    await ref.read(usageActionProvider.notifier).collectLast();
    await _core.close();
    commonPrint.log('exit');
  }

  @protected
  Future<void> exitApplication() async {
    await system.exit();
    windowPort?.forceExit();
  }

  Future<void> handleClose([bool exit = true]) async {
    if (ref.read(appSettingProvider).minimizeOnExit || !exit) {
      if (system.isDesktop) {
        await _savePreferencesSafely();
      }
      await app?.moveTaskToBack();
      await windowPort?.hide();
    } else {
      await handleExit();
    }
  }

  Future<void> updateVisible() async {
    await windowPort?.toggle();
  }

  void updateTun() {
    ref
        .read(setupActionProvider.notifier)
        .setTun(!ref.read(patchClashConfigProvider).tun.enable);
  }

  void updateSystemProxy() {
    ref
        .read(networkSettingProvider.notifier)
        .update((state) => state.copyWith(systemProxy: !state.systemProxy));
  }

  Future<void> copyProxyEnv() async {
    final port = ref.read(
      patchClashConfigProvider.select((state) => state.mixedPort),
    );
    await Clipboard.setData(
      ClipboardData(text: proxyEnvCommand(port, isWindows: system.isWindows)),
    );
  }

  void updateAutoLaunch() {
    ref
        .read(appSettingProvider.notifier)
        .update((state) => state.copyWith(autoLaunch: !state.autoLaunch));
  }

  /// Logs a tray the platform refuses rather than throwing, as the first
  /// show at startup has no caller to report to.
  Future<void> updateTray() async {
    try {
      await trayPort?.update(
        trayState: ref.read(trayStateProvider),
        traffic: ref.read(
          trafficsProvider.select(
            (state) => state.list.safeLast(const Traffic()),
          ),
        ),
        read: globalState.container.read,
      );
    } catch (error) {
      commonPrint.log(
        'Tray operation failed: ${compactError(error)}',
        logLevel: LogLevel.error,
      );
    }
  }

  Future<void> updateLocalIp() async {
    await Future.delayed(commonDuration);
    ref.read(localIpProvider.notifier).value = await getLocalIpAddress();
  }
}
