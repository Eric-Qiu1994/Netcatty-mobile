import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';
import 'package:netcatty_mobile/infrastructure/http_client_provider.dart';
import 'package:netcatty_mobile/infrastructure/remote_desktop/vnc_client.dart';
import 'package:netcatty_mobile/infrastructure/ssh/sftp_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/infrastructure/sync/cloud_sync_service.dart';
import 'package:netcatty_mobile/infrastructure/sync/netcatty_crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('HostProfile.toString() does not leak plaintext password', () {
    final host = HostProfile({
      'id': 'h1',
      'label': 'Prod',
      'hostname': '10.0.0.1',
      'port': 22,
      'password': 'super-secret-password',
    });
    expect(host.toString(), isNot(contains('super-secret-password')));
    expect(host.toString(), contains('10.0.0.1:22'));
  });

  test('VaultRepository strips groupConfigs and identities secrets from prefs',
      () async {
    final repo = await VaultRepository.open();
    final vault = VaultData.empty().copyWith(extras: {
      'groupConfigs': [
        {
          'path': 'prod',
          'password': 'group-ssh-password',
          'rdpConfig': {'password': 'group-rdp-password'},
          'vncConfig': {'password': 'group-vnc-password'},
          'proxyConfig': {'password': 'group-proxy-password'},
        },
      ],
      'identities': [
        {
          'id': 'ident-1',
          'password': 'ident-password',
          'passphrase': 'ident-passphrase',
          'privateKey': '-----BEGIN PRIVATE KEY-----',
        },
      ],
    });
    await repo.saveVault(vault);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('netcatty_mobile_vault_v1')!;
    expect(raw, isNot(contains('group-ssh-password')));
    expect(raw, isNot(contains('group-rdp-password')));
    expect(raw, isNot(contains('group-vnc-password')));
    expect(raw, isNot(contains('group-proxy-password')));
    expect(raw, isNot(contains('ident-password')));
    expect(raw, isNot(contains('ident-passphrase')));
    expect(raw, isNot(contains('BEGIN PRIVATE KEY')));

    final freshRepo = await VaultRepository.open();
    final loaded = await freshRepo.loadVault();
    final group = (loaded.extras['groupConfigs'] as List).first as Map;
    expect(group['password'], 'group-ssh-password');
    expect((group['rdpConfig'] as Map)['password'], 'group-rdp-password');
    final ident = (loaded.extras['identities'] as List).first as Map;
    expect(ident['password'], 'ident-password');
    expect(ident['passphrase'], 'ident-passphrase');
    expect(ident['privateKey'], '-----BEGIN PRIVATE KEY-----');
  });

  test('VaultRepository isolates SyncVersionCheckpoint per target', () async {
    final repo = await VaultRepository.open();
    const cpA = SyncVersionCheckpoint(
      target: 'webdav:https://a.example/dav',
      version: 3,
      vaultFingerprint: 'fp-a',
    );
    const cpB = SyncVersionCheckpoint(
      target: 'googleDrive:appDataFolder',
      version: 7,
      vaultFingerprint: 'fp-b',
    );
    await repo.saveSyncVersionCheckpoint(cpA);
    await repo.saveSyncVersionCheckpoint(cpB);

    final loadedA = await repo.loadSyncVersionCheckpoint(target: cpA.target);
    final loadedB = await repo.loadSyncVersionCheckpoint(target: cpB.target);
    expect(loadedA?.version, 3);
    expect(loadedB?.version, 7);
  });

  test('NetcattyCrypto.decrypt rejects out-of-range kdfIterations and bad IV',
      () async {
    final badIter = SyncedVaultFile(
      meta: {
        'algorithm': 'AES-256-GCM',
        'kdf': 'PBKDF2',
        'salt': base64Encode(List<int>.filled(32, 1)),
        'iv': base64Encode(List<int>.filled(12, 2)),
        'kdfIterations': 99999999,
      },
      payload: base64Encode(List<int>.filled(32, 3)),
    );
    await expectLater(
      NetcattyCrypto.decrypt(badIter, 'pass'),
      throwsA(isA<FormatException>()),
    );

    final badIv = SyncedVaultFile(
      meta: {
        'algorithm': 'AES-256-GCM',
        'kdf': 'PBKDF2',
        'salt': base64Encode(List<int>.filled(32, 1)),
        'iv': base64Encode(List<int>.filled(4, 2)),
        'kdfIterations': 10000,
      },
      payload: base64Encode(List<int>.filled(32, 3)),
    );
    await expectLater(
      NetcattyCrypto.decrypt(badIv, 'pass'),
      throwsA(isA<FormatException>()),
    );
  });

  test('LocalFileTransferService blocks path traversal and missing resume file',
      () async {
    final root = await Directory.systemTemp.createTemp('netcatty-sftp-test-');
    addTearDown(() => root.delete(recursive: true));
    final local = LocalFileTransferService.atDirectory(root.path);
    expect(
      () => local.joinPath(root.path, '../escape.txt'),
      throwsA(isA<StateError>()),
    );
    expect(
      () => local.joinPath(root.path, 'sub/escape.txt'),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      local.writeStream(
        '${root.path}${Platform.pathSeparator}missing.part',
        Stream.value(Uint8List.fromList([1, 2, 3])),
        startOffset: 10,
        truncate: false,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('VncClient rejects No-Auth downgrade when password is configured',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) {
      socket.add(ascii.encode('RFB 003.008\n'));
      socket.listen((_) {}, onDone: socket.close);
      Future<void>.delayed(const Duration(milliseconds: 20), () {
        socket.add([1, 1]); // 1 security type: None (1)
      });
    });

    final client = VncClient(
      host: '127.0.0.1',
      port: server.port,
      password: 'expected-password',
    );
    await expectLater(
      client.connect(timeout: const Duration(seconds: 3)),
      throwsA(isA<SocketException>()),
    );
  });

  test('AiService SSE tolerates empty finish_reason and keepalives', () async {
    final client = MockClient.streaming((request, bodyStream) async {
      final sse = [
        'data: ping\n\n',
        'data: {"choices":[{"delta":{"content":"{\\"message\\":\\"ok\\"}" },"finish_reason":""}]}\n\n',
        'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n',
        'data: [DONE]\n\n',
      ].join();
      return http.StreamedResponse(
        Stream.value(utf8.encode(sse)),
        200,
        headers: {'content-type': 'Text/Event-Stream; charset=utf-8'},
      );
    });
    final service = AiService(client: client);
    final chunks = <String>[];
    final reply = await service.sendMessage(
      request: 'hello',
      history: const [],
      settings: const AppSettings(aiEndpoint: 'https://api.example.com/v1'),
      apiKey: 'k',
      hostSummary: 'h',
      onProgress: chunks.add,
    );
    expect(reply.content, 'ok');
    expect(chunks, isNotEmpty);
  });

  test('AiWorkspace recovers cleanly from corrupted storage JSON', () async {
    final workspace = AiWorkspace(
      read: (key) async => '{not valid json',
      write: (_, __) async {},
    );
    expect(await workspace.profiles(), isEmpty);
    final conv = await workspace.conversation('host-1');
    expect(conv.messages, isEmpty);
  });

  test('TimeoutHttpClient times out stalled response body streams', () async {
    final controller = StreamController<List<int>>();
    addTearDown(controller.close);
    final inner = MockClient.streaming((request, bodyStream) async {
      return http.StreamedResponse(controller.stream, 200);
    });
    final client = TimeoutHttpClient(
      inner,
      timeout: const Duration(milliseconds: 50),
    );
    final response = await client.send(
      http.Request('GET', Uri.parse('https://example.com')),
    );
    await expectLater(
      response.stream.bytesToString(),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('buildRdpFileContent strips CRLF injection', () {
    final host = HostProfile({
      'id': 'rdp1',
      'label': 'Win',
      'hostname': '10.0.0.2\r\nalternate shell:s:cmd.exe',
      'port': 3389,
      'username': 'admin\r\nevil:s:1',
    });
    final rdp = buildRdpFileContent(host);
    expect(rdp, isNot(contains('\r\nalternate shell:')));
    expect(rdp, isNot(contains('\r\nevil:')));
  });

  test('CloudSyncService synchronizeAll works with 2 enabled providers',
      () async {
    final repo = await VaultRepository.open();
    await repo.saveMasterPassword('sync-pass');
    final webdav = const SyncConnection(
      type: SyncProviderType.webdav,
      endpoint: 'https://dav.example.com/netcatty',
      username: 'u',
      secret: 'p',
      enabled: true,
    );
    final gdrive = const SyncConnection(
      type: SyncProviderType.googleDrive,
      endpoint: 'appDataFolder',
      secret: 'access-token',
      enabled: true,
    );
    await repo.saveProviderConnection(webdav, setAsActive: true);
    await repo.saveProviderConnection(gdrive, setAsActive: false);

    String? davStored;
    String? driveStored;
    String? driveId;
    final mock = MockClient((request) async {
      final url = request.url.toString();
      if (url.startsWith('https://dav.example.com/')) {
        if (request.method == 'GET') {
          if (davStored == null) return http.Response('', 404);
          return http.Response(davStored!, 200, headers: {'etag': '"dav-1"'});
        }
        if (request.method == 'PUT') {
          davStored = request.body;
          return http.Response('', 201);
        }
        if (request.method == 'MOVE') {
          return http.Response('', 204);
        }
      }
      if (url.contains('googleapis.com/drive/v3/files') &&
          request.method == 'GET' &&
          url.contains('spaces=appDataFolder')) {
        return http.Response(
          jsonEncode({
            'files': driveId == null ? [] : [{'id': driveId}],
          }),
          200,
        );
      }
      if (url.contains('googleapis.com/upload/drive/v3/files') &&
          request.method == 'POST') {
        driveId = 'gd-file-1';
        final parts = request.body.split('\r\n\r\n');
        driveStored = parts.last.split('\r\n--').first;
        return http.Response(jsonEncode({'id': driveId}), 200);
      }
      if (url.contains('googleapis.com/drive/v3/files/gd-file-1') &&
          request.method == 'GET') {
        return http.Response(
          driveStored ?? '{}',
          200,
          headers: {'etag': '"gd-1"'},
        );
      }
      return http.Response('unexpected ${request.method} $url', 500);
    });

    final service = CloudSyncService(
      repo,
      client: mock,
      deviceId: 'dev-1',
      appVersion: '1.6.5',
    );
    final vault = VaultData.empty().copyWith(hosts: [
      HostProfile({'id': 'h1', 'label': 'Alpha', 'hostname': '1.2.3.4'}),
    ]);
    final result = await service.synchronizeAll(vault);
    await result.acknowledge?.call();
    expect(result.message, contains('2'));
    expect(davStored, isNotNull);
    expect(driveStored, isNotNull);
    // Active provider must remain webdav (not clobbered by Google Drive resourceId save).
    final active = await repo.loadSyncConnection();
    expect(active?.type, SyncProviderType.webdav);
  });
}
