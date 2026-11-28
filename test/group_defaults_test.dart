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
}
