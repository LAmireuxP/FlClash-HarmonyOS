import 'dart:convert';

import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/preferences.dart';

Package _package(
  String name, {
  String? label,
  bool system = false,
  bool internet = true,
  int lastUpdateTime = 0,
}) {
  return Package(
    packageName: name,
    label: label ?? name,
    system: system,
    internet: internet,
    lastUpdateTime: lastUpdateTime,
  );
}

class _PickerSystemAction extends SystemAction {
  List<Package> picked = const [];

  @override
  Future<List<Package>> requestPackages() async => picked;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('$packageName/app');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('App.selectPackages', () {
    void answer(Future<Object?> Function(MethodCall call) handler) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return handler(call);
          });
    }

    test('parses the packages the system picker returns', () async {
      MethodCall? received;
      answer((call) async {
        received = call;
        return jsonEncode([
          {
            'packageName': 'com.example.chat',
            'label': 'Chat',
            'system': false,
            'internet': true,
            'lastUpdateTime': 1700000000,
          },
          {
            'packageName': 'com.example.maps',
            'label': 'Maps',
            'system': true,
            'internet': false,
            'lastUpdateTime': 1700000001,
          },
        ]);
      });

      final packages = await App().selectPackages();

      expect(received?.method, 'selectPackages');
      expect(packages, [
        _package('com.example.chat', label: 'Chat', lastUpdateTime: 1700000000),
        _package(
          'com.example.maps',
          label: 'Maps',
          system: true,
          internet: false,
          lastUpdateTime: 1700000001,
        ),
      ]);
    });

    test('returns no packages for null, empty or empty list answers', () async {
      for (final reply in [null, '', '[]']) {
        answer((_) async => reply);
        expect(await App().selectPackages(), isEmpty, reason: '$reply');
      }
    });

    test('keeps getPackages asking the platform for every package', () async {
      final methods = <String>[];
      answer((call) async {
        methods.add(call.method);
        return jsonEncode([
          {
            'packageName': 'com.example.browser',
            'label': 'Browser',
            'system': false,
            'internet': true,
            'lastUpdateTime': 0,
          },
        ]);
      });

      expect(await App().getPackages(), hasLength(1));
      expect(methods, ['getPackages']);
    });
  });

  group('package label cache', () {
    test('round-trips through preferences', () async {
      await mockPreferences();
      expect(await preferences.getPackageLabels(), isEmpty);

      await preferences.savePackageLabels({
        'com.example.chat': 'Chat',
        'com.example.maps': '地图',
      });

      expect(await preferences.getPackageLabels(), {
        'com.example.chat': 'Chat',
        'com.example.maps': '地图',
      });
    });

    test('ignores a malformed stored value', () async {
      await mockPreferences({'packageLabels': '{not json'});
      expect(await preferences.getPackageLabels(), isEmpty);
    });
  });

  group('SystemAction package selection', () {
    late ProviderContainer container;
    late _PickerSystemAction action;

    setUp(() async {
      await mockPreferences();
      action = _PickerSystemAction();
      container = ProviderContainer(
        overrides: [systemActionProvider.overrideWith(() => action)],
      );
      addTearDown(container.dispose);
    });

    test(
      'merges picked packages into the package list and caches labels',
      () async {
        container.read(packagesProvider.notifier).value = [
          _package('com.existing', label: 'Old label'),
          _package('com.kept', label: 'Kept'),
        ];
        action.picked = [
          _package('com.existing', label: 'New label'),
          _package('com.picked', label: 'Picked'),
        ];

        final selected = await container
            .read(systemActionProvider.notifier)
            .selectPackages();

        expect(selected, hasLength(2));
        expect(
          container
              .read(packagesProvider)
              .map((package) => package.packageName),
          ['com.existing', 'com.kept', 'com.picked'],
        );
        expect(container.read(packagesProvider).first.label, 'New label');
        expect(await preferences.getPackageLabels(), {
          'com.existing': 'New label',
          'com.picked': 'Picked',
        });
      },
    );

    test(
      'leaves the package list and cache alone when nothing is picked',
      () async {
        final existing = [_package('com.existing', label: 'Existing')];
        container.read(packagesProvider.notifier).value = existing;
        await preferences.savePackageLabels({'com.cached': 'Cached'});

        final selected = await container
            .read(systemActionProvider.notifier)
            .selectPackages();

        expect(selected, isEmpty);
        expect(container.read(packagesProvider), existing);
        expect(await preferences.getPackageLabels(), {'com.cached': 'Cached'});
      },
    );

    test('hydrates saved and cached apps with friendly labels', () async {
      await preferences.savePackageLabels({'com.cached': 'Cached App'});
      final real = _package('com.real', label: 'Real App', system: true);
      container.read(packagesProvider.notifier).value = [real];

      await container.read(systemActionProvider.notifier).hydratePackages([
        'com.saved',
        'com.cached',
        'com.real',
      ]);

      final packages = {
        for (final package in container.read(packagesProvider))
          package.packageName: package,
      };
      expect(packages.keys, hasLength(3));
      expect(packages['com.real'], same(real));
      expect(packages['com.cached']?.label, 'Cached App');
      expect(packages['com.saved']?.label, 'com.saved');
    });

    test('does not duplicate packages it already knows', () async {
      await preferences.savePackageLabels({'com.cached': 'Cached App'});
      await container.read(systemActionProvider.notifier).hydratePackages([
        'com.cached',
      ]);
      final before = container.read(packagesProvider).length;

      await container.read(systemActionProvider.notifier).hydratePackages([
        'com.cached',
      ]);

      expect(container.read(packagesProvider), hasLength(before));
    });
  });
}
