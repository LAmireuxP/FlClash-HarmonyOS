import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/picker.dart';
import 'package:test/test.dart';

base class _LocalPlatformFile extends PlatformFile {
  _LocalPlatformFile(this._file);

  final File _file;

  @override
  String get name => _file.uri.pathSegments.last;

  @override
  Uri get uri => _file.uri;

  @override
  XFile get xFile => XFile(_file.path);

  @override
  Future<int> length() => _file.length();

  @override
  Future<Uint8List> readAsBytes() => _file.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() =>
      _file.openRead().map(Uint8List.fromList);
}

void main() {
  group('saveFileInitialDirectory', () {
    test('omits the sandbox path on HarmonyOS', () async {
      var read = false;
      final directory = await saveFileInitialDirectory(
        isOhos: true,
        downloadDirPath: () async {
          read = true;
          return '/data/storage/el2/base/haps/entry/files/downloads';
        },
      );

      expect(directory, isNull);
      expect(read, isFalse);
    });

    test('uses the download directory elsewhere', () async {
      final directory = await saveFileInitialDirectory(
        isOhos: false,
        downloadDirPath: () async => '/downloads',
      );

      expect(directory, '/downloads');
    });
  });

  group('PlatformFileExt.readBytes', () {
    test('loads bytes from the picked file path', () async {
      final directory = await Directory.systemTemp.createTemp(
        'fl_clash_picker_test_',
      );
      addTearDown(() => directory.delete(recursive: true));

      final file = File('${directory.path}/profile.yaml');
      await file.writeAsString('mixed-port: 7890');

      final platformFile = _LocalPlatformFile(file);

      final bytes = await platformFile.readBytes();

      expect(String.fromCharCodes(bytes), 'mixed-port: 7890');
    });
  });
}
