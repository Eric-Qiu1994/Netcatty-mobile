import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';

void main() {
  test('explainSshConnectionError explains PQC-only KEX failures (#4699)', () {
    final pqc = explainSshConnectionError(
      Exception('Failed to negotiate key exchange: mlkem768x25519-sha256'),
    );
    expect(pqc, isA<StateError>());
    expect(pqc.toString(), contains('curve25519-sha256'));

    final genericKex = explainSshConnectionError(
      Exception('No matching kex algorithm'),
    );
    expect(genericKex, isA<StateError>());
    expect(genericKex.toString(), contains('ssh -Q kex'));

    final unrelated = StateError('connection refused');
    expect(identical(explainSshConnectionError(unrelated), unrelated), isTrue);
  });

  test('redactAiText strips ZLE escapes (#4637) and masks tcpdump ip.port (#4668)',
      () {
    const raw =
        '\x1b=\x1b(B12:00:00 IP 192.168.1.10.54321 > 10.0.0.5.443: Flags [S]\x1b>\n'
        'Host 203.0.113.10.example.com Linux 6.12.111-amd64';
    final cleaned = redactAiText(raw);
    expect(cleaned, isNot(contains('\x1b=')));
    expect(cleaned, isNot(contains('\x1b>')));
    expect(cleaned, isNot(contains('\x1b(B')));
    expect(cleaned, contains('[IP REDACTED].54321'));
    expect(cleaned, contains('[IP REDACTED].443'));
    expect(cleaned, isNot(contains('192.168.1.10')));
    expect(cleaned, contains('203.0.113.10.example.com'));
    expect(cleaned, contains('6.12.111-amd64'));
  });

  test('AiService.sendMessage honors UI language (#4649)', () async {
    String? sentSystemPrompt;
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      sentSystemPrompt = ((body['messages'] as List).first as Map)['content']
          ?.toString();
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '{"message":"ok"}'}
            }
          ]
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final service = AiService(client: client);
    await service.sendMessage(
      request: 'status?',
      history: const [],
      settings: const AppSettings(
        aiEndpoint: 'https://api.example.com/v1',
        language: 'en',
      ),
      apiKey: 'k',
      hostSummary: 'h',
    );
    expect(sentSystemPrompt, contains('Reply in English'));
  });
}
