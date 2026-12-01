import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';

void main() {
  test('resolveHostWithGroupDefaults inherits parent and child group defaults',
      () {
    final host = HostProfile({
      'id': 'h1',
      'label': 'DB',
      'hostname': 'db.internal',
      'group': 'Prod/DB',
    });
    final extras = <String, dynamic>{
      'groupConfigs': [
        {
          'path': 'Prod',
          'username': 'ubuntu',
          'port': 2222,
          'identityFileId': 'key-prod',
        },
        {
          'path': 'Prod/DB',
          'port': 2202,
        },
      ],
    };

    final resolved = resolveHostWithGroupDefaults(host, extras);
    expect(resolved.username, 'ubuntu');
    expect(resolved.port, 2202);
    expect(resolved.identityFileId, 'key-prod');
  });

  test('resolveHostWithGroupDefaults respects explicit host overrides', () {
    final host = HostProfile({
      'id': 'h2',
      'label': 'App',
      'hostname': 'app.internal',
      'username': 'deploy',
      'port': 22,
      'group': 'Prod',
    });
    final extras = <String, dynamic>{
      'groupConfigs': [
        {
          'path': 'Prod',
          'username': 'ubuntu',
          'port': 2222,
        },
      ],
    };

    final resolved = resolveHostWithGroupDefaults(host, extras);
    expect(resolved.username, 'deploy');
    expect(resolved.port, 22);
  });

  test('resolveHostWithGroupDefaults inherits RDP and VNC group defaults', () {
    final rdpHost = HostProfile({
      'id': 'h3',
      'label': 'WinBox',
      'hostname': '2001:db8::10',
      'protocol': 'rdp',
      'group': 'Desktops',
    });
    final vncHost = HostProfile({
      'id': 'h4',
      'label': 'VncBox',
      'hostname': 'vnc.internal',
      'protocol': 'vnc',
      'group': 'Desktops',
    });
    final extras = <String, dynamic>{
      'groupConfigs': [
        {
          'path': 'Desktops',
          'rdpConfig': {
            'enabled': true,
            'username': 'rdp-admin',
            'password': 'rdp-secret',
            'domain': 'CORP',
            'port': 3390,
          },
          'vncConfig': {
            'enabled': true,
            'username': 'vnc-user',
            'password': 'vnc-secret',
            'port': 5901,
          },
        },
      ],
    };

    final resolvedRdp = resolveHostWithGroupDefaults(rdpHost, extras);
    expect(resolvedRdp.username, 'rdp-admin');
    expect(resolvedRdp.password, 'rdp-secret');
    expect(resolvedRdp.port, 3390);
    expect((resolvedRdp.data['rdpConfig'] as Map)['domain'], 'CORP');

    final rdpFile = buildRdpFileContent(resolvedRdp);
    expect(rdpFile, contains('full address:s:[2001:db8::10]:3390\r\n'));
    expect(rdpFile, contains('domain:s:CORP\r\n'));
    expect(rdpFile, contains('use redirection server name:i:1\r\n'));

    final resolvedVnc = resolveHostWithGroupDefaults(vncHost, extras);
    expect(resolvedVnc.username, 'vnc-user');
    expect(resolvedVnc.password, 'vnc-secret');
    expect(resolvedVnc.port, 5901);
  });

  test('resolveHostWithGroupDefaults allows Direct (no proxy) on groups', () {
    final host = HostProfile({
      'id': 'h5',
      'label': 'Local',
      'hostname': '10.0.0.5',
      'group': 'corp/local/lab',
    });
    final childDirectExtras = <String, dynamic>{
      'groupConfigs': [
        {'path': 'corp', 'proxyProfileId': 'corp-proxy'},
        {'path': 'corp/local', 'directProxy': true},
      ],
    };
    final resolvedDirect =
        resolveHostWithGroupDefaults(host, childDirectExtras);
    expect(resolvedDirect.data['directProxy'], true);
    expect(resolvedDirect.data['proxyDisabled'], true);
    expect(resolvedDirect.proxyProfileId, isNull);

    final childProxyExtras = <String, dynamic>{
      'groupConfigs': [
        {'path': 'corp', 'directProxy': true},
        {'path': 'corp/local', 'proxyProfileId': 'local-proxy'},
      ],
    };
    final resolvedProxy = resolveHostWithGroupDefaults(host, childProxyExtras);
    expect(resolvedProxy.proxyProfileId, 'local-proxy');
    expect(resolvedProxy.data['directProxy'], isNull);

    final sameGroupExtras = <String, dynamic>{
      'groupConfigs': [
        {
          'path': 'corp',
          'directProxy': true,
          'proxyProfileId': 'corp-proxy',
        },
      ],
    };
    final resolvedSameGroup =
        resolveHostWithGroupDefaults(host, sameGroupExtras);
    expect(resolvedSameGroup.data['directProxy'], true);
    expect(resolvedSameGroup.proxyProfileId, isNull);
  });
}
