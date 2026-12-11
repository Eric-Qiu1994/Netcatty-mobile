import 'dart:async';
import 'dart:convert';

import '../../domain/models/settings.dart';
import 'ai_service.dart';

/// Mobile-only configuration. Never serialized into the desktop vault.
class AiProviderProfile {
  const AiProviderProfile(
      {required this.id,
      required this.name,
      required this.endpoint,
      required this.models,
      this.apiKey = '',
      this.jsonMode = false,
      this.reasoning = true});
  final String id, name, endpoint, apiKey;
  final List<String> models;
  final bool jsonMode, reasoning;
  AppSettings apply(AppSettings base) => base.copyWith(
      aiEndpoint: endpoint, aiModels: models, aiModel: models.first);
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'endpoint': endpoint,
        'apiKey': apiKey,
        'models': models,
        'jsonMode': jsonMode,
        'reasoning': reasoning
      };
  factory AiProviderProfile.fromJson(Map<String, dynamic> value) {
    final models = (value['models'] as List? ?? [])
        .whereType<String>()
        .where((s) => s.trim().isNotEmpty)
        .toSet()
        .toList();
    return AiProviderProfile(
        id: value['id'] as String,
        name: value['name'] as String,
        endpoint: value['endpoint'] as String,
        apiKey: value['apiKey'] as String? ?? '',
        models: models.isEmpty ? [defaultAiModel] : models,
        jsonMode: value['jsonMode'] == true,
        reasoning: value['reasoning'] != false);
  }
}

class AiConversation {
  const AiConversation({this.messages = const [], this.summary = ''});
  final List<AiChatMessage> messages;
  final String summary;
  Map<String, dynamic> toJson() => {
        'summary': summary,
        'messages': messages
            .map((m) => {
                  'role': m.role.name,
                  'content': m.content,
                  'command': m.command
                })
            .toList()
      };
  factory AiConversation.fromJson(Map<String, dynamic> json) => AiConversation(
      summary: json['summary'] as String? ?? '',
      messages: (json['messages'] as List? ?? [])
          .whereType<Map>()
          .map((m) => AiChatMessage(
              role: m['role'] == 'assistant'
                  ? AiChatRole.assistant
                  : AiChatRole.user,
              content: m['content'] as String? ?? '',
              command: m['command'] as String?))
          .toList());
}

/// Stores secrets and chat history through the same secure store as vault keys.
/// Serial writes ensure an older callback cannot resurrect a deleted history.
class AiWorkspace {
  AiWorkspace({required this.read, required this.write});
  final Future<String?> Function(String) read;
  final Future<void> Function(String, String?) write;
  Future<void> _pending = Future.value();
  Future<void> _save(String key, String? value) {
    final next = _pending.then((_) => write(key, value));
    _pending = next.catchError((Object _) {});
    return next;
  }

  static List<AiProviderProfile> _decodeProfiles(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      final result = <AiProviderProfile>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          result.add(
            AiProviderProfile.fromJson(Map<String, dynamic>.from(item)),
          );
        } on Object {
          // Skip malformed profile entries.
        }
      }
      return result;
    } on Object {
      return [];
    }
  }

  Future<List<AiProviderProfile>> profiles() async {
    await _pending;
    return _decodeProfiles(await read('profiles'));
  }

  /// Import legacy mobile configuration once without changing the shared vault.
  /// The marker prevents a deleted imported provider from being resurrected.
  Future<void> migrateLegacyProvider(AppSettings settings, String apiKey) {
    final next = _pending.then((_) async {
      if (await read('legacyMigrated') == 'true') return;
      final configured = apiKey.trim().isNotEmpty ||
          settings.aiEndpoint != const AppSettings().aiEndpoint ||
          settings.aiModel != defaultAiModel ||
          settings.aiModels.any((model) => model != defaultAiModel);
      if (configured) {
        final entries = _decodeProfiles(await read('profiles'));
        var migrated = entries
            .where((p) =>
                p.id == 'legacy-mobile' ||
                (p.endpoint == settings.aiEndpoint &&
                    p.apiKey == apiKey &&
                    p.models.contains(settings.aiModel)))
            .firstOrNull;
        if (migrated == null) {
          migrated = AiProviderProfile(
              id: 'legacy-mobile',
              name: '原有配置',
              endpoint: settings.aiEndpoint,
              apiKey: apiKey,
              models: {settings.aiModel, ...settings.aiModels}.toList());
          entries.add(migrated);
          await write(
              'profiles', jsonEncode(entries.map((p) => p.toJson()).toList()));
        }
        if (await read('activeProfile') == null) {
          await write('activeProfile', migrated.id);
        }
        await write('model.${migrated.id}', settings.aiModel);
      }
      await write('legacyMigrated', 'true');
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<bool> riskAcknowledged() async {
    await _pending;
    return await read('riskAcknowledged') == 'true';
  }

  Future<void> acknowledgeRisk() => _save('riskAcknowledged', 'true');

  Future<void> saveProfiles(List<AiProviderProfile> profiles) =>
      _save('profiles', jsonEncode(profiles.map((p) => p.toJson()).toList()));
  Future<String?> activeProfile() async {
    await _pending;
    return read('activeProfile');
  }

  Future<void> setActiveProfile(String? id) => _save('activeProfile', id);
  Future<String?> preferredModel(String id) async {
    await _pending;
    return read('model.$id');
  }

  Future<void> setPreferredModel(String id, String model) =>
      _save('model.$id', model);
  static const _maxStoredConversationChars = 512 * 1024;

  Future<AiConversation> conversation(String hostId) async {
    await _pending;
    final value = await read('history.$hostId');
    if (value == null || value.isEmpty) return const AiConversation();
    if (value.length > _maxStoredConversationChars) {
      // Quarantine/reset oversized legacy chat record (upstream #4774).
      unawaited(saveConversation(hostId, null));
      return const AiConversation();
    }
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map) return const AiConversation();
      return AiConversation.fromJson(Map<String, dynamic>.from(decoded));
    } on Object {
      return const AiConversation();
    }
  }

  Future<void> saveConversation(String hostId, AiConversation? conversation) {
    final next = _pending.then((_) async {
      // Also enforce the preference at write time: a late UI callback must
      // not resurrect history after the user turned persistence off.
      if (conversation != null && await read('remember.$hostId') == 'false') {
        return;
      }
      await write('history.$hostId',
          conversation == null ? null : jsonEncode(conversation.toJson()));
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<bool> remembersHistory(String hostId) async {
    await _pending;
    return await read('remember.$hostId') != 'false';
  }

  Future<void> setRememberHistory(String hostId, bool value) async {
    await _save('remember.$hostId', '$value');
    if (!value) await saveConversation(hostId, null);
  }
}

/// Strips short ZLE/terminal keyboard-mode escape sequences (upstream #4637)
/// such as ESC =, ESC >, ESC 7/8, ESC M, and charset designations ESC ( B.
String stripShortTerminalEscapes(String text) => text.replaceAll(
      RegExp(r'\x1b(?:\([A-Za-z0-9]|[=>78M])'),
      '',
    );

/// Redacts tcpdump/ss dotted-port IPv4 addresses (upstream #4668), keeping the
/// port intact while leaving hostnames (e.g. 203.0.113.10.example.com) and
/// version numbers untouched.
String _redactTcpdumpIpPort(String text) {
  final pattern = RegExp(
    r'(?<![A-Za-z0-9._-])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,5})(?![A-Za-z0-9_-])(?=(?:\s|[:,>)\]]|$))',
  );
  return text.replaceAllMapped(pattern, (match) {
    final o1 = int.tryParse(match.group(1)!) ?? -1;
    final o2 = int.tryParse(match.group(2)!) ?? -1;
    final o3 = int.tryParse(match.group(3)!) ?? -1;
    final o4 = int.tryParse(match.group(4)!) ?? -1;
    final port = int.tryParse(match.group(5)!) ?? -1;
    if (o1 > 255 || o2 > 255 || o3 > 255 || o4 > 255 || port < 0 || port > 65535) {
      return match.group(0)!;
    }
    return '[IP REDACTED].$port';
  });
}

/// Best-effort redaction, not a guarantee. The preview remains user-reviewable.
String redactAiText(String text,
    {Iterable<String> identities = const [], bool redactSecrets = true}) {
  var result = stripShortTerminalEscapes(text);
  if (redactSecrets) {
    result = result.replaceAll(
        RegExp(
            r'-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----'),
        '[PRIVATE KEY REDACTED]');
    result = result.replaceAllMapped(
        RegExp(
            r'(authorization\s*:\s*bearer\s+|(?:api[_-]?key|token|password|secret)\s*[=:]\s*)[^\s,;]+',
            caseSensitive: false),
        (m) => '${m[1]}[REDACTED]');
    result = result.replaceAll(
        RegExp(r'\b(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9_]{16,})\b'),
        '[TOKEN REDACTED]');
    result = _redactTcpdumpIpPort(result);
  }
  final sorted = identities.where((s) => s.isNotEmpty).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final identity in sorted) {
    result = result.replaceAll(identity, '[HOST]');
  }
  return result;
}
