import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/infrastructure/sync/cloud_oauth_service.dart';
import 'package:netcatty_mobile/infrastructure/sync/cloud_sync_service.dart';
import 'package:netcatty_mobile/infrastructure/sync/netcatty_crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final secureValues = <String, String>{};

  setUp(() {
    secureValues.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
      final arguments = Map<String, dynamic>.from(call.arguments as Map);
      final key = arguments['key']?.toString();
      switch (call.method) {
        case 'write':
          secureValues[key!] = arguments['value'].toString();
          return null;
        case 'read':
          return secureValues[key];
        case 'delete':
          secureValues.remove(key);
          return null;
        case 'deleteAll':
          secureValues.clear();
          return null;
        case 'readAll':
          return Map<String, String>.from(secureValues);
        default:
          return null;
      }
    });
  });

  test('CloudOAuthService generates valid PKCE and auth URLs', () async {
    final pkce = await CloudOAuthService.generatePkceChallenge();
    expect(pkce.codeVerifier.length, greaterThanOrEqualTo(43));
    expect(pkce.codeChallenge.contains('='), isFalse);
    expect(pkce.state, isNotEmpty);

    final googleUri = CloudOAuthService.buildGoogleAuthUri(
      clientId: 'g-client-id',
      redirectUri: 'http://127.0.0.1:54321/callback',
      pkce: pkce,
    );
    expect(googleUri.host, 'accounts.google.com');
    expect(googleUri.queryParameters['client_id'], 'g-client-id');
    expect(googleUri.queryParameters['code_challenge_method'], 'S256');
    expect(
      googleUri.queryParameters['scope'],
      contains('https://www.googleapis.com/auth/drive.appdata'),
    );

    final oneDriveUri = CloudOAuthService.buildOneDriveAuthUri(
      clientId: 'od-client-id',
      redirectUri: 'http://127.0.0.1:54321/callback',
      pkce: pkce,
    );
    expect(oneDriveUri.host, 'login.microsoftonline.com');
    expect(oneDriveUri.queryParameters['client_id'], 'od-client-id');
    expect(
      oneDriveUri.queryParameters['scope'],
      contains('Files.ReadWrite.AppFolder'),
    );

    final code = CloudOAuthService.extractCodeFromCallbackUri(
      Uri.parse(
        'http://127.0.0.1:54321/callback?code=auth-code-1&state=${pkce.state}',
      ),
      expectedState: pkce.state,
    );
    expect(code, 'auth-code-1');
  });

  test('Google Drive sync discovers, uploads, downloads, and refreshes token',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveMasterPassword('master-pass');
    await repository.saveSyncConnection(
      const SyncConnection(
        type: SyncProviderType.googleDrive,
        endpoint: '',
        secret: 'expired-access-token',
        refreshToken: 'valid-refresh-token',
        oauthClientId: 'google-client-id',
        tokenExpiresAt: 1,
      ),
    );

    String? storedJson;
    var refreshCalls = 0;
    final client = MockClient((request) async {
      if (request.url.toString() == CloudOAuthService.googleTokenUrl) {
        refreshCalls++;
        return http.Response(
          jsonEncode({
            'access_token': 'fresh-access-token',
            'expires_in': 3600,
          }),
          200,
        );
      }
      if (request.url.host == 'www.googleapis.com' &&
          request.url.path == '/drive/v3/files' &&
          request.method == 'GET') {
        expect(
          request.headers['authorization'],
          'Bearer fresh-access-token',
        );
        return http.Response(
          jsonEncode({
            'files': storedJson == null
                ? []
                : [
                    {'id': 'gdrive-file-1', 'name': 'netcatty-vault.json'}
                  ],
          }),
          200,
        );
      }
      if (request.url.host == 'www.googleapis.com' &&
          request.url.path == '/upload/drive/v3/files' &&
          request.method == 'POST') {
        expect(request.body, contains('appDataFolder'));
        final start = request.body.indexOf('{"meta"');
        final end = request.body.lastIndexOf('\r\n--');
        storedJson = request.body.substring(start, end).trim();
        return http.Response(jsonEncode({'id': 'gdrive-file-1'}), 200);
      }
      if (request.url.path == '/drive/v3/files/gdrive-file-1' &&
          request.method == 'GET') {
        return http.Response(storedJson!, 200);
      }
      return http.Response('Not found', 404);
    });

    final service = CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-1',
      appVersion: '1.5.7',
    );

    final local = VaultData(
      hosts: [
        HostProfile.create(
          id: 'h-drive-1',
          label: 'Drive Host',
          hostname: '10.0.0.1',
          username: 'root',
        ),
      ],
      keys: [],
      snippets: [],
      customGroups: [],
    );

    final result = await service.synchronize(local);
    expect(refreshCalls, 1);
    expect(storedJson, isNotNull);
    expect(result.vault.hosts.single.label, 'Drive Host');
    final savedConn = await repository.loadSyncConnection();
    expect(savedConn?.resourceId, 'gdrive-file-1');
    expect(savedConn?.secret, 'fresh-access-token');

    final remoteEncrypted = SyncedVaultFile.fromJson(
      jsonDecode(storedJson!) as Map<String, dynamic>,
    );
    final decrypted = await NetcattyCrypto.decrypt(
      remoteEncrypted,
      'master-pass',
    );
    expect(decrypted.hosts.single.label, 'Drive Host');
  });

  test('OneDrive sync uploads to approot and downloads via graph downloadUrl',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveMasterPassword('master-pass');
    await repository.saveSyncConnection(
      SyncConnection(
        type: SyncProviderType.oneDrive,
        endpoint: '',
        secret: 'od-access-token',
        refreshToken: 'od-refresh-token',
        oauthClientId: 'od-client-id',
        tokenExpiresAt: DateTime.now().millisecondsSinceEpoch + 3600000,
      ),
    );

    String? storedJson;
    final client = MockClient((request) async {
      if (request.url.toString() ==
              'https://graph.microsoft.com/v1.0/me/drive/special/approot:/netcatty-vault.json' ||
          request.url.toString() ==
              'https://graph.microsoft.com/v1.0/me/drive/items/od-item-1') {
        if (storedJson == null) return http.Response('', 404);
        return http.Response(
          jsonEncode({
            'id': 'od-item-1',
            'eTag': '"etag-1"',
            '@microsoft.graph.downloadUrl':
                'https://download.example.com/netcatty-vault.json',
          }),
          200,
        );
      }
      if (request.url.toString() ==
          'https://download.example.com/netcatty-vault.json') {
        return http.Response(storedJson!, 200);
      }
      if (request.url.toString() ==
              'https://graph.microsoft.com/v1.0/me/drive/special/approot:/netcatty-vault.json:/content' &&
          request.method == 'PUT') {
        storedJson = request.body;
        return http.Response(jsonEncode({'id': 'od-item-1'}), 200);
      }
      return http.Response('Not found', 404);
    });

    final service = CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-2',
      appVersion: '1.5.7',
    );

    final local = VaultData(
      hosts: [
        HostProfile.create(
          id: 'h-od-1',
          label: 'OneDrive Host',
          hostname: '10.0.0.2',
          username: 'ubuntu',
        ),
      ],
      keys: [],
      snippets: [],
      customGroups: [],
    );

    final uploadRes = await service.synchronize(local);
    expect(uploadRes.vault.hosts.single.label, 'OneDrive Host');
    expect(storedJson, isNotNull);

    final versions = await service.inspectVersions(VaultData.empty());
    expect(versions.cloudVersion, 1);
  });

  test('Multi-provider storage preserves all providers and respects enabled',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveMasterPassword('master-pass');

    await repository.saveProviderConnection(
      const SyncConnection(
        type: SyncProviderType.webdav,
        endpoint: 'https://dav.example.com/netcatty',
        username: 'alice',
        secret: 'pw-1',
        enabled: true,
      ),
      setAsActive: false,
    );
    await repository.saveProviderConnection(
      const SyncConnection(
        type: SyncProviderType.googleDrive,
        endpoint: '',
        secret: 'gd-token',
        enabled: false,
      ),
      setAsActive: false,
    );
    await repository.saveProviderConnection(
      const SyncConnection(
        type: SyncProviderType.oneDrive,
        endpoint: '',
        secret: 'od-token',
        enabled: true,
      ),
      setAsActive: true,
    );

    final all = await repository.loadAllSyncConnections();
    expect(all.length, 3);
    expect(all[SyncProviderType.webdav]?.endpoint,
        'https://dav.example.com/netcatty');
    expect(all[SyncProviderType.googleDrive]?.enabled, isFalse);
    expect(all[SyncProviderType.oneDrive]?.secret, 'od-token');

    final enabled = await repository.loadEnabledSyncConnections();
    expect(
      enabled.map((c) => c.type).toSet(),
      {SyncProviderType.webdav, SyncProviderType.oneDrive},
    );

    const defaultConn = SyncConnection(
      type: SyncProviderType.webdav,
      endpoint: 'https://dav.example.com',
    );
    expect(defaultConn.enabled, isFalse);

    final settings = AppSettings.fromJson({
      'syncFontSize': 16,
      'settingsCompactness': 'compact',
      'syncCompactness': 'comfortable',
      'snippetsCompactness': 'compact',
      'snippetsViewMode': 'compactGrid',
    });
    expect(settings.syncFontSize, 16);
    expect(settings.settingsCompactness, 'compact');
    expect(settings.syncCompactness, 'comfortable');
    expect(settings.snippetsCompactness, 'compact');
    expect(settings.snippetsViewMode, 'compactGrid');
  });
}
