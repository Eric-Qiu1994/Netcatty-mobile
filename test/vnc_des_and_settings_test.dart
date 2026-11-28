import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/remote_desktop/vnc_client.dart';

void main() {
  test('AppSettings persists snippetsFontSize and settingsFontSize', () {
    final settings = AppSettings.fromJson({
      'snippetsFontSize': 18,
      'settingsFontSize': 16,
      'serverViewMode': 'compactGrid',
    });
    expect(settings.snippetsFontSize, 18.0);
    expect(settings.settingsFontSize, 16.0);
    expect(settings.serverViewMode, 'compactGrid');
    expect(settings.toJson()['snippetsFontSize'], 18.0);
    expect(settings.toJson()['settingsFontSize'], 16.0);
  });

  test('HostProfile supports rdp and vnc protocols', () {
    final rdp = HostProfile.create(
      id: 'r1',
      label: 'Win',
      hostname: '10.0.0.10',
      username: 'Administrator',
      port: 3389,
      protocol: HostProtocol.rdp,
    );
    final vnc = HostProfile.create(
      id: 'v1',
      label: 'Desktop',
      hostname: '10.0.0.11',
      username: '',
      port: 5900,
      protocol: HostProtocol.vnc,
    );
    expect(rdp.protocol, HostProtocol.rdp);
    expect(vnc.protocol, HostProtocol.vnc);
  });

  test('vncEncryptChallenge produces deterministic 16-byte DES response', () {
    final challenge = List<int>.generate(16, (i) => i);
    final resp1 = vncEncryptChallenge('secret', challenge);
    final resp2 = vncEncryptChallenge('secret', challenge);
    final respOther = vncEncryptChallenge('other', challenge);
    expect(resp1, hasLength(16));
    expect(resp1, equals(resp2));
    expect(resp1, isNot(equals(respOther)));
  });
}
