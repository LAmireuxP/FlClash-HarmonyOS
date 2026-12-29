import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/mitm_trust.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

const _pem = '''-----BEGIN CERTIFICATE-----
MIIBxjCCAW2gAwIBAgIUE7mKNCkR6iuATGzZPqCqjJNFbKswCgYIKoZIzj0EAwIw
MDEQMA4GA1UECgwHRmxDbGFzaDEcMBoGA1UEAwwTRmxDbGFzaCBDQSBURVNUMDAw
MTAgFw0yNjEwMjQxNjUzMTRaGA8yMTI2MDkzMDE2NTMxNFowMDEQMA4GA1UECgwH
RmxDbGFzaDEcMBoGA1UEAwwTRmxDbGFzaCBDQSBURVNUMDAwMTBZMBMGByqGSM49
AgEGCCqGSM49AwEHA0IABNn15sIzPbxvIn77jfHEL4v74KwWE39G7UhONuQavnNQ
Z8ozH+LJNXhfZ6E990ijPShyDUPcbGz8IUs0FkW46qWjYzBhMB0GA1UdDgQWBBTB
xMV0LGSPvHhH2n4Mg4I8o7ZSYjAfBgNVHSMEGDAWgBTBxMV0LGSPvHhH2n4Mg4I8
o7ZSYjAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIBBjAKBggqhkjOPQQD
AgNHADBEAiBjQdoVkwyA4Zdcrh1gSvx2PDQO6AxrH90fxTt4ZvNEIAIgBg80krDn
billN9o10i2kxHN/yZkuSW4xpVUtd6kxP2s=
-----END CERTIFICATE-----
''';

final _ca = MitmCertificate(
  pem: _pem,
  fingerprint:
      '56:84:B9:9A:4C:8E:9C:B4:F3:63:94:25:A5:D2:B6:1C:'
      '2D:4B:05:C6:53:15:36:26:8B:AC:4A:2F:D7:37:8D:17',
  subject: 'FlClash CA TEST0001',
  notBefore: DateTime.utc(2026, 10, 24),
  notAfter: DateTime.utc(2126, 9, 30),
);

class _MockApp extends Mock implements App {}

void main() {
  setUpAll(() => loadAppLocalizations(const Locale('en')));

  Future<String> issueLeaf() async => 'leaf pem';

  group('OhosMitmTrustStore', () {
    test('reports ready when the user store contains the CA', () async {
      final app = _MockApp();
      when(
        () => app.locateCaCertificate(any()),
      ).thenAnswer((_) async => (user: true, system: false, root: false));

      final check = await OhosMitmTrustStore(app).check(_ca, issueLeaf);
      expect(check.trust, MitmTrust.ready);
      expect(check.systemStore, isFalse);
    });

    test('reports notInstalled when absent from stores', () async {
      final app = _MockApp();
      when(
        () => app.locateCaCertificate(any()),
      ).thenAnswer((_) async => (user: false, system: false, root: false));

      final check = await OhosMitmTrustStore(app).check(_ca, issueLeaf);
      expect(check.trust, MitmTrust.notInstalled);
    });

    test('falls back to manualRequired when query fails', () async {
      final app = _MockApp();
      when(
        () => app.locateCaCertificate(any()),
      ).thenThrow(StateError('denied'));

      final check = await OhosMitmTrustStore(app).check(_ca, issueLeaf);
      expect(check.trust, MitmTrust.manualRequired);
    });

    test('installs through platform dialog and throws on failure', () async {
      final app = _MockApp();
      when(
        () => app.installCaCertificate(
          any(),
          name: any(named: 'name'),
          fileName: any(named: 'fileName'),
        ),
      ).thenAnswer((_) async => MitmInstallOutcome.installed);

      expect(
        await OhosMitmTrustStore(app).install(_ca),
        MitmInstallOutcome.installed,
      );

      when(
        () => app.installCaCertificate(
          any(),
          name: any(named: 'name'),
          fileName: any(named: 'fileName'),
        ),
      ).thenAnswer((_) async => null);

      await expectLater(
        OhosMitmTrustStore(app).install(_ca),
        throwsA(isA<MessageException>()),
      );
    });

    test('remove directs the user to system certificate settings', () async {
      final app = _MockApp();
      expect(
        await OhosMitmTrustStore(app).remove(_ca),
        MitmRemoveOutcome.userStore,
      );
    });
  });
}
