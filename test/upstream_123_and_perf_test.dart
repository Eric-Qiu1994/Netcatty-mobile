import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('AiService.testConnection validates default model via /models (0 tokens)',
      () async {
    var chatCalls = 0;
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/models')) {
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'gpt-4o-mini'},
              {'id': 'models/gemini-2.5-flash'},
            ],
          }),
          200,
        );
      }
      chatCalls++;
      return http.Response('{}', 200);
    });
    final service = AiService(client: client);
    final res = await service.testConnection(
      endpoint: 'https://api.example.com/v1',
      apiKey: 'k',
      model: 'gemini-2.5-flash',
    );
    expect(res.ok, isTrue);
    expect(res.modelVerified, isTrue);
    expect(chatCalls, 0);
  });

  test('AiService.testConnection falls back to /chat/completions and fails on bad model',
      () async {
    var probeCalls = 0;
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/models')) {
        return http.Response(jsonEncode({'data': [{'id': 'other-model'}]}), 200);
      }
      probeCalls++;
      return http.Response(
        jsonEncode({'error': {'message': 'model not found'}}),
        404,
      );
    });
    final service = AiService(client: client);
    await expectLater(
      service.testConnection(
        endpoint: 'https://api.example.com/v1',
        apiKey: 'k',
        model: 'missing-model',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(contains('missing-model'), contains('model not found')),
        ),
      ),
    );
    expect(probeCalls, 1);
  });

  test('AiWorkspace quarantines oversized conversation records (#4774)',
      () async {
    String? stored = 'x' * (600 * 1024);
    final workspace = AiWorkspace(
      read: (_) async => stored,
      write: (_, value) async => stored = value,
    );
    final conv = await workspace.conversation('host-1');
    expect(conv.messages, isEmpty);
    await Future<void>.delayed(Duration.zero);
    expect(stored, isNull);
  });

  test('VaultRepository bulk readAll cache hydrates vault & sync configs and loadSettingsPreview is synchronous',
      () async {
    final repo = await VaultRepository.open();
    await repo.saveSettings(
      const AppSettings(language: 'en', terminalFontSize: 16),
    );
    await repo.saveMasterPassword('mpass');
    await repo.saveProviderConnection(
      const SyncConnection(
        type: SyncProviderType.webdav,
        endpoint: 'https://dav.example.com',
        secret: 'dav-sec',
        enabled: true,
      ),
      setAsActive: true,
    );
    await repo.saveVault(
      VaultData.empty().copyWith(hosts: [
        HostProfile({
          'id': 'h1',
          'label': 'Box',
          'hostname': '10.0.0.1',
          'password': 'pw1',
        }),
      ]),
    );

    final fresh = await VaultRepository.open();
    final preview = fresh.loadSettingsPreview();
    expect(preview.language, 'en');
    expect(preview.terminalFontSize, 16);

    final loadedVault = await fresh.loadVault();
    expect(loadedVault.hosts.single.password, 'pw1');
    expect(await fresh.readMasterPassword(), 'mpass');
    final sync = await fresh.loadSyncConnection();
    expect(sync?.secret, 'dav-sec');
  });
}
