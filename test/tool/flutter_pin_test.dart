import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

void main() {
  test('the HAP build pins the Flutter OHOS fork, its branch and the SDK', () {
    final workflow =
        loadYaml(File('.github/workflows/build.yaml').readAsStringSync())
            as YamlMap;
    final environment = workflow['env'] as YamlMap;
    final version = environment['FLUTTER_VERSION'] as String;
    final branch = environment['FLUTTER_BRANCH'] as String;

    expect(version, '3.50.0+ohos-0.0.1-pre');
    expect(branch, 'oh-3.50.0-preview');
    expect(environment['SDK_VERSION'], '26.0.0.821');

    final steps =
        ((workflow['jobs'] as YamlMap)['ohos'] as YamlMap)['steps'] as YamlList;
    final setup = steps.cast<YamlMap>().singleWhere(
      (step) => step['name'] == 'Setup Flutter With OpenHarmony',
    );
    final inputs = setup['with'] as YamlMap;
    expect(inputs['channel'], r'${{ env.FLUTTER_BRANCH }}');
    expect(inputs['flutter-version'], r'${{ env.FLUTTER_VERSION }}');
    expect(
      inputs['git-source'],
      'https://gitcode.com/CPF-Flutter/flutter_flutter.git',
    );
  });
}
