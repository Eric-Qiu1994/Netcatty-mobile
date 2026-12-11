import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models/host.dart';
import '../../domain/models/settings.dart';
import '../../domain/models/vault.dart';
import 'background_image_service.dart';
import '../ai/ai_workspace.dart';

final vaultRepositoryProvider = Provider<VaultRepository>(
  (ref) => throw StateError('VaultRepository has not been initialized'),
);

enum VaultChangeOrigin { local, remote }

class VaultChange {
  const VaultChange(this.vault, this.origin);

  final VaultData vault;
  final VaultChangeOrigin origin;
}

class VaultRepository {
  VaultRepository._(
    this._preferences,
    this._secureStorage,
    this._backgroundImageService,
  );

  static const _vaultKey = 'netcatty_mobile_vault_v1';
  static const _settingsKey = 'netcatty_mobile_settings_v1';
  static const _syncKey = 'netcatty_mobile_sync_v1';
  static const _syncConnectionsKey = 'netcatty_mobile_sync_connections_v1';
  static const _syncVersionKey = 'netcatty_mobile_sync_version_v1';
  static const _syncReplicaKey = 'netcatty_mobile_pending_sync_v2';
  static const _masterPasswordKey = 'netcatty.mobile.sync.masterPassword';
  static const _aiApiKey = 'netcatty.mobile.ai.apiKey';
  static const _deviceIdKey = 'netcatty_mobile_device_id_v1';

  final SharedPreferences _preferences;
  final FlutterSecureStorage _secureStorage;
  final BackgroundImageService _backgroundImageService;
  final _changes = StreamController<VaultChange>.broadcast();
  late final aiWorkspace = AiWorkspace(
    read: (key) => _readSecret('netcatty.mobile.ai.workspace.$key'),
    write: (key, value) =>
        _writeSecret('netcatty.mobile.ai.workspace.$key', value),
  );
  VaultData? _cachedVault;
  Future<VaultData>? _vaultLoad;
  bool _vaultSecretsLoaded = false;
  Map<String, String>? _secretsCache;
  Future<Map<String, String>?>? _secretsLoad;

  Future<Map<String, String>?> _loadAllSecrets() {
    final cached = _secretsCache;
    if (cached != null) return Future.value(cached);
    final inflight = _secretsLoad;
    if (inflight != null) return inflight;
    final op = _secureStorage.readAll().then<Map<String, String>?>((all) {
      final map = Map<String, String>.from(all);
      _secretsCache = map;
      return map;
    }).catchError((Object _) => null).whenComplete(() {
      _secretsLoad = null;
    });
    _secretsLoad = op;
    return op;
  }

  Future<String?> _readSecret(String key) async {
    final cached = _secretsCache;
    if (cached != null) return cached[key];
    final all = await _loadAllSecrets();
    if (all != null) return all[key];
    return _secureStorage.read(key: key);
  }

  Future<void> _deleteSecret(String key) async {
    final cached = _secretsCache;
    if (cached != null && !cached.containsKey(key)) return;
    cached?.remove(key);
    await _secureStorage.delete(key: key);
  }

  static Future<VaultRepository> open({
    BackgroundImageService? backgroundImageService,
  }) async {
    final repository = VaultRepository._(
      await SharedPreferences.getInstance(),
      const FlutterSecureStorage(
        aOptions: AndroidOptions(encryptedSharedPreferences: true),
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.first_unlock_this_device,
        ),
      ),
      backgroundImageService ?? BackgroundImageService(),
    );
    repository.loadVaultPreview();
    return repository;
  }

  Future<void> dispose() => _changes.close();

  /// Emits only user-originated mutations. Cloud sync listens to this stream
  /// so applying a downloaded vault never schedules an upload loop.
  Stream<VaultData> get localChanges => _changes.stream
      .where((event) => event.origin == VaultChangeOrigin.local)
      .map((event) => event.vault);

  /// Returns the non-secret part of the vault directly from the in-memory
  /// preferences snapshot. This lets list-oriented screens render without
  /// waiting for platform keychain calls.
  VaultData? loadVaultPreview() {
    if (_cachedVault != null) return _cachedVault;
    try {
      return _cachedVault = _readStoredVault();
    } on Object {
      return null;
    }
  }

  Future<VaultData> loadVault() {
    if (_vaultSecretsLoaded && _cachedVault != null) {
      return Future.value(_cachedVault);
    }
    final active = _vaultLoad;
    if (active != null) return active;
    final operation = _loadVaultWithSecrets();
    _vaultLoad = operation;
    return operation.whenComplete(() {
      if (identical(_vaultLoad, operation)) _vaultLoad = null;
    });
  }

  VaultData _readStoredVault() {
    final raw = _preferences.getString(_vaultKey);
    if (raw == null) return VaultData.empty();
    return VaultData.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<VaultData> _loadVaultWithSecrets() async {
    final vault = _cachedVault ?? _readStoredVault();
    final secrets = await _loadAllSecrets();
    if (secrets != null) {
      for (final host in vault.hosts) {
        _hydrateHostSecretsFromMap(host, secrets);
      }
      for (final key in vault.keys) {
        _hydrateKeySecretsFromMap(key, secrets);
      }
      for (final profile in vault.proxyProfiles) {
        _hydrateProxySecretsFromMap(profile, secrets);
      }
      _hydrateExtraSecretsFromMap(vault, secrets);
    } else {
      await Future.wait([
        ...vault.hosts.map(_loadHostSecrets),
        ...vault.keys.map(_loadKeySecrets),
        ...vault.proxyProfiles.map(_loadProxySecrets),
        _loadExtraSecrets(vault),
      ]);
    }
    // A metadata-only edit (for example a snippet mutation) may complete while
    // platform keychain reads are still in flight. Keep that newer snapshot;
    // its host/key objects already received the hydrated secrets above.
    final latest = _cachedVault;
    final result = latest != null && !identical(latest, vault) ? latest : vault;
    _cachedVault = result;
    _vaultSecretsLoaded = true;
    return result;
  }

  void _hydrateHostSecretsFromMap(
    HostProfile host,
    Map<String, String> secrets,
  ) {
    final password = secrets['host.${host.id}.password'];
    final telnet = secrets['host.${host.id}.telnetPassword'];
    final proxyPassword = secrets['host.${host.id}.proxyPassword'];
    if (password != null) host.data['password'] = password;
    if (telnet != null) host.data['telnetPassword'] = telnet;
    if (proxyPassword != null && host.data['proxyConfig'] is Map) {
      host.data['proxyConfig'] = {
        ...Map<String, dynamic>.from(host.data['proxyConfig'] as Map),
        'password': proxyPassword,
      };
    }
  }

  void _hydrateKeySecretsFromMap(
    SshKeyProfile key,
    Map<String, String> secrets,
  ) {
    final privateKey = secrets['key.${key.id}.private'];
    final passphrase = secrets['key.${key.id}.passphrase'];
    if (privateKey != null) key.data['privateKey'] = privateKey;
    if (passphrase != null) key.data['passphrase'] = passphrase;
  }

  void _hydrateProxySecretsFromMap(
    ProxyProfile profile,
    Map<String, String> secrets,
  ) {
    final password = secrets['proxy.${profile.id}.password'];
    if (password != null && profile.data['config'] is Map) {
      profile.data['config'] = {
        ...Map<String, dynamic>.from(profile.data['config'] as Map),
        'password': password,
      };
    }
  }

  void _hydrateExtraSecretsFromMap(
    VaultData vault,
    Map<String, String> secrets,
  ) {
    final rawGroupConfigs = vault.extras['groupConfigs'];
    if (rawGroupConfigs is List) {
      final hydrated = <dynamic>[];
      for (final item in rawGroupConfigs) {
        if (item is! Map) {
          hydrated.add(item);
          continue;
        }
        final copy = Map<String, dynamic>.from(item);
        final keyId = _extraItemKey(copy);
        if (keyId != null) {
          final pw = secrets['groupConfig.$keyId.password'];
          final rdpPw = secrets['groupConfig.$keyId.rdpPassword'];
          final vncPw = secrets['groupConfig.$keyId.vncPassword'];
          final proxyPw = secrets['groupConfig.$keyId.proxyPassword'];
          if (pw != null) copy['password'] = pw;
          if (rdpPw != null && copy['rdpConfig'] is Map) {
            copy['rdpConfig'] = {
              ...Map<String, dynamic>.from(copy['rdpConfig'] as Map),
              'password': rdpPw,
            };
          }
          if (vncPw != null && copy['vncConfig'] is Map) {
            copy['vncConfig'] = {
              ...Map<String, dynamic>.from(copy['vncConfig'] as Map),
              'password': vncPw,
            };
          }
          if (proxyPw != null && copy['proxyConfig'] is Map) {
            copy['proxyConfig'] = {
              ...Map<String, dynamic>.from(copy['proxyConfig'] as Map),
              'password': proxyPw,
            };
          }
        }
        hydrated.add(copy);
      }
      vault.extras['groupConfigs'] = hydrated;
    }

    final rawIdentities = vault.extras['identities'];
    if (rawIdentities is List) {
      final hydrated = <dynamic>[];
      for (final item in rawIdentities) {
        if (item is! Map) {
          hydrated.add(item);
          continue;
        }
        final copy = Map<String, dynamic>.from(item);
        final keyId = _extraItemKey(copy);
        if (keyId != null) {
          final pw = secrets['identity.$keyId.password'];
          final pp = secrets['identity.$keyId.passphrase'];
          final pk = secrets['identity.$keyId.privateKey'];
          if (pw != null) copy['password'] = pw;
          if (pp != null) copy['passphrase'] = pp;
          if (pk != null) copy['privateKey'] = pk;
        }
        hydrated.add(copy);
      }
      vault.extras['identities'] = hydrated;
    }
  }

  Future<void> _loadHostSecrets(HostProfile host) async {
    final values = await Future.wait([
      _secureStorage.read(
        key: 'host.${host.id}.password',
      ),
      _secureStorage.read(
        key: 'host.${host.id}.telnetPassword',
      ),
      _secureStorage.read(
        key: 'host.${host.id}.proxyPassword',
      ),
    ]);
    final password = values[0];
    final telnet = values[1];
    final proxyPassword = values[2];
    if (password != null) host.data['password'] = password;
    if (telnet != null) host.data['telnetPassword'] = telnet;
    if (proxyPassword != null && host.data['proxyConfig'] is Map) {
      host.data['proxyConfig'] = {
        ...Map<String, dynamic>.from(host.data['proxyConfig'] as Map),
        'password': proxyPassword,
      };
    }
  }

  Future<void> _loadKeySecrets(SshKeyProfile key) async {
    final values = await Future.wait([
      _secureStorage.read(
        key: 'key.${key.id}.private',
      ),
      _secureStorage.read(
        key: 'key.${key.id}.passphrase',
      ),
    ]);
    final privateKey = values[0];
    final passphrase = values[1];
    if (privateKey != null) key.data['privateKey'] = privateKey;
    if (passphrase != null) key.data['passphrase'] = passphrase;
  }

  Future<void> _loadProxySecrets(ProxyProfile profile) async {
    final password = await _secureStorage.read(
      key: 'proxy.${profile.id}.password',
    );
    if (password != null && profile.data['config'] is Map) {
      profile.data['config'] = {
        ...Map<String, dynamic>.from(profile.data['config'] as Map),
        'password': password,
      };
    }
  }

  static String? _extraItemKey(Map<dynamic, dynamic> item) {
    final id = item['id']?.toString().trim();
    if (id != null && id.isNotEmpty) return id;
    final path = item['path']?.toString().trim();
    if (path != null && path.isNotEmpty) return path;
    return null;
  }

  Future<void> _loadExtraSecrets(VaultData vault) async {
    final rawGroupConfigs = vault.extras['groupConfigs'];
    if (rawGroupConfigs is List) {
      final hydrated = <dynamic>[];
      for (final item in rawGroupConfigs) {
        if (item is! Map) {
          hydrated.add(item);
          continue;
        }
        final copy = Map<String, dynamic>.from(item);
        final keyId = _extraItemKey(copy);
        if (keyId != null) {
          final values = await Future.wait([
            _secureStorage.read(key: 'groupConfig.$keyId.password'),
            _secureStorage.read(key: 'groupConfig.$keyId.rdpPassword'),
            _secureStorage.read(key: 'groupConfig.$keyId.vncPassword'),
            _secureStorage.read(key: 'groupConfig.$keyId.proxyPassword'),
          ]);
          if (values[0] != null) copy['password'] = values[0];
          if (values[1] != null && copy['rdpConfig'] is Map) {
            copy['rdpConfig'] = {
              ...Map<String, dynamic>.from(copy['rdpConfig'] as Map),
              'password': values[1],
            };
          }
          if (values[2] != null && copy['vncConfig'] is Map) {
            copy['vncConfig'] = {
              ...Map<String, dynamic>.from(copy['vncConfig'] as Map),
              'password': values[2],
            };
          }
          if (values[3] != null && copy['proxyConfig'] is Map) {
            copy['proxyConfig'] = {
              ...Map<String, dynamic>.from(copy['proxyConfig'] as Map),
              'password': values[3],
            };
          }
        }
        hydrated.add(copy);
      }
      vault.extras['groupConfigs'] = hydrated;
    }

    final rawIdentities = vault.extras['identities'];
    if (rawIdentities is List) {
      final hydrated = <dynamic>[];
      for (final item in rawIdentities) {
        if (item is! Map) {
          hydrated.add(item);
          continue;
        }
        final copy = Map<String, dynamic>.from(item);
        final keyId = _extraItemKey(copy);
        if (keyId != null) {
          final values = await Future.wait([
            _secureStorage.read(key: 'identity.$keyId.password'),
            _secureStorage.read(key: 'identity.$keyId.passphrase'),
            _secureStorage.read(key: 'identity.$keyId.privateKey'),
          ]);
          if (values[0] != null) copy['password'] = values[0];
          if (values[1] != null) copy['passphrase'] = values[1];
          if (values[2] != null) copy['privateKey'] = values[2];
        }
        hydrated.add(copy);
      }
      vault.extras['identities'] = hydrated;
    }
  }

  Future<void> _saveExtraSecrets(VaultData vault) async {
    final rawGroupConfigs = vault.extras['groupConfigs'];
    if (rawGroupConfigs is List) {
      for (final item in rawGroupConfigs) {
        if (item is! Map) continue;
        final keyId = _extraItemKey(item);
        if (keyId == null) continue;
        await _writeSecret(
          'groupConfig.$keyId.password',
          item['password']?.toString(),
        );
        final rdp = item['rdpConfig'];
        await _writeSecret(
          'groupConfig.$keyId.rdpPassword',
          rdp is Map ? rdp['password']?.toString() : null,
        );
        final vnc = item['vncConfig'];
        await _writeSecret(
          'groupConfig.$keyId.vncPassword',
          vnc is Map ? vnc['password']?.toString() : null,
        );
        final proxy = item['proxyConfig'];
        await _writeSecret(
          'groupConfig.$keyId.proxyPassword',
          proxy is Map ? proxy['password']?.toString() : null,
        );
      }
    }
    final rawIdentities = vault.extras['identities'];
    if (rawIdentities is List) {
      for (final item in rawIdentities) {
        if (item is! Map) continue;
        final keyId = _extraItemKey(item);
        if (keyId == null) continue;
        await _writeSecret(
          'identity.$keyId.password',
          item['password']?.toString(),
        );
        await _writeSecret(
          'identity.$keyId.passphrase',
          item['passphrase']?.toString(),
        );
        await _writeSecret(
          'identity.$keyId.privateKey',
          item['privateKey']?.toString(),
        );
      }
    }
  }

  Future<void> _deleteRemovedExtraSecrets(
    VaultData previous,
    VaultData current,
  ) async {
    final currentGroupIds = <String>{};
    if (current.extras['groupConfigs'] is List) {
      for (final item in current.extras['groupConfigs'] as List) {
        if (item is Map) {
          final keyId = _extraItemKey(item);
          if (keyId != null) currentGroupIds.add(keyId);
        }
      }
    }
    if (previous.extras['groupConfigs'] is List) {
      for (final item in previous.extras['groupConfigs'] as List) {
        if (item is Map) {
          final keyId = _extraItemKey(item);
          if (keyId != null && !currentGroupIds.contains(keyId)) {
            await _secureStorage.delete(key: 'groupConfig.$keyId.password');
            await _secureStorage.delete(key: 'groupConfig.$keyId.rdpPassword');
            await _secureStorage.delete(key: 'groupConfig.$keyId.vncPassword');
            await _secureStorage.delete(
              key: 'groupConfig.$keyId.proxyPassword',
            );
          }
        }
      }
    }
    final currentIdentityIds = <String>{};
    if (current.extras['identities'] is List) {
      for (final item in current.extras['identities'] as List) {
        if (item is Map) {
          final keyId = _extraItemKey(item);
          if (keyId != null) currentIdentityIds.add(keyId);
        }
      }
    }
    if (previous.extras['identities'] is List) {
      for (final item in previous.extras['identities'] as List) {
        if (item is Map) {
          final keyId = _extraItemKey(item);
          if (keyId != null && !currentIdentityIds.contains(keyId)) {
            await _secureStorage.delete(key: 'identity.$keyId.password');
            await _secureStorage.delete(key: 'identity.$keyId.passphrase');
            await _secureStorage.delete(key: 'identity.$keyId.privateKey');
          }
        }
      }
    }
  }

  Future<void> saveVault(VaultData vault, {bool remote = false}) async {
    final activeLoad = _vaultLoad;
    if (activeLoad != null) await activeLoad;
    final previousRaw = _preferences.getString(_vaultKey);
    final previous = previousRaw == null
        ? null
        : VaultData.fromJson(
            jsonDecode(previousRaw) as Map<String, dynamic>,
          );
    for (final host in vault.hosts) {
      await _writeSecret('host.${host.id}.password', host.password);
      await _writeSecret(
        'host.${host.id}.telnetPassword',
        host.data['telnetPassword']?.toString(),
      );
      final proxy = host.proxyConfig;
      await _writeSecret('host.${host.id}.proxyPassword', proxy?.password);
    }
    for (final key in vault.keys) {
      await _writeSecret('key.${key.id}.private', key.privateKey);
      await _writeSecret('key.${key.id}.passphrase', key.passphrase);
    }
    for (final profile in vault.proxyProfiles) {
      final config = profile.config;
      await _writeSecret('proxy.${profile.id}.password', config?.password);
    }
    await _saveExtraSecrets(vault);
    final sanitized = _withoutSecrets(vault);
    await _preferences.setString(_vaultKey, jsonEncode(sanitized.toJson()));
    if (previous != null) {
      final hostIds = vault.hosts.map((value) => value.id).toSet();
      final keyIds = vault.keys.map((value) => value.id).toSet();
      final proxyIds = vault.proxyProfiles.map((value) => value.id).toSet();
      for (final host in previous.hosts.where(
        (value) => !hostIds.contains(value.id),
      )) {
        await _deleteSecret('host.${host.id}.password');
        await _deleteSecret('host.${host.id}.telnetPassword');
        await _deleteSecret('host.${host.id}.proxyPassword');
      }
      for (final proxy in previous.proxyProfiles.where(
        (value) => !proxyIds.contains(value.id),
      )) {
        await _deleteSecret('proxy.${proxy.id}.password');
      }
      for (final key in previous.keys.where(
        (value) => !keyIds.contains(value.id),
      )) {
        await _deleteSecret('key.${key.id}.private');
        await _deleteSecret('key.${key.id}.passphrase');
      }
      await _deleteRemovedExtraSecrets(previous, vault);
    }
    _cachedVault = vault;
    _vaultSecretsLoaded = true;
    _changes.add(VaultChange(
      vault,
      remote ? VaultChangeOrigin.remote : VaultChangeOrigin.local,
    ));
  }

  /// Persists fields that never contain credentials without touching the
  /// platform keychain. This is intentionally limited to controller paths that
  /// only change snippets or other known non-secret metadata.
  Future<void> saveVaultMetadata(VaultData vault) async {
    final previousCache = _cachedVault;
    _cachedVault = vault;
    try {
      final sanitized = _withoutSecrets(vault);
      await _preferences.setString(_vaultKey, jsonEncode(sanitized.toJson()));
      _changes.add(VaultChange(vault, VaultChangeOrigin.local));
    } on Object {
      if (identical(_cachedVault, vault)) _cachedVault = previousCache;
      rethrow;
    }
  }

  VaultData _withoutSecrets(VaultData vault) {
    final sanitized = VaultData.fromJson(vault.toJson());
    for (final host in sanitized.hosts) {
      host.data.remove('password');
      host.data.remove('telnetPassword');
      if (host.data['proxyConfig'] is Map) {
        host.data['proxyConfig'] =
            Map<String, dynamic>.from(host.data['proxyConfig'] as Map)
              ..remove('password');
      }
    }
    for (final key in sanitized.keys) {
      key.data['privateKey'] = '';
      key.data.remove('passphrase');
    }
    for (final profile in sanitized.proxyProfiles) {
      if (profile.data['config'] is Map) {
        profile.data['config'] =
            Map<String, dynamic>.from(profile.data['config'] as Map)
              ..remove('password');
      }
    }
    if (sanitized.extras['groupConfigs'] is List) {
      sanitized.extras['groupConfigs'] =
          (sanitized.extras['groupConfigs'] as List).map((item) {
        if (item is! Map) return item;
        final copy = Map<String, dynamic>.from(item)..remove('password');
        for (final key in const ['rdpConfig', 'vncConfig', 'proxyConfig']) {
          if (copy[key] is Map) {
            copy[key] = Map<String, dynamic>.from(copy[key] as Map)
              ..remove('password');
          }
        }
        return copy;
      }).toList(growable: false);
    }
    if (sanitized.extras['identities'] is List) {
      sanitized.extras['identities'] =
          (sanitized.extras['identities'] as List).map((item) {
        if (item is! Map) return item;
        return Map<String, dynamic>.from(item)
          ..remove('password')
          ..remove('passphrase')
          ..remove('privateKey');
      }).toList(growable: false);
    }
    return sanitized;
  }

  AppSettings loadSettingsPreview() {
    final raw = _preferences.getString(_settingsKey);
    if (raw == null) return const AppSettings();
    try {
      return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      return const AppSettings();
    }
  }

  Future<AppSettings> loadSettings() async {
    final raw = _preferences.getString(_settingsKey);
    if (raw == null) return const AppSettings();
    final settings = AppSettings.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    if (settings.customBackgroundPath.trim().isEmpty) {
      return settings;
    }
    String resolvedPath;
    try {
      resolvedPath = await _backgroundImageService.resolveStoredPath(
        settings.customBackgroundPath,
      );
    } on Object {
      return settings;
    }
    final resolved = resolvedPath == settings.customBackgroundPath
        ? settings
        : settings.copyWith(customBackgroundPath: resolvedPath);
    var portablePath = settings.customBackgroundPath;
    if (!portablePath.startsWith(BackgroundImageService.managedPathPrefix)) {
      try {
        portablePath = await _backgroundImageService.toStoredPath(resolvedPath);
      } on Object {
        return resolved;
      }
    }
    if (portablePath != settings.customBackgroundPath) {
      await _preferences.setString(
        _settingsKey,
        jsonEncode(
          resolved.copyWith(customBackgroundPath: portablePath).toJson(),
        ),
      );
    }
    return resolved;
  }

  Future<void> saveSettings(AppSettings settings) async {
    var portablePath = settings.customBackgroundPath;
    try {
      portablePath = await _backgroundImageService.toStoredPath(portablePath);
    } on Object {
      // Keep settings writable if the platform storage API is unavailable.
    }
    final persisted = settings.copyWith(customBackgroundPath: portablePath);
    await _preferences.setString(_settingsKey, jsonEncode(persisted.toJson()));
  }

  Future<SyncConnection?> loadSyncConnection() async {
    final raw = _preferences.getString(_syncKey);
    if (raw == null) return null;
    final connection = SyncConnection.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    final secret = await _readSecret('sync.provider.secret');
    final sessionToken = await _readSecret('sync.provider.sessionToken');
    final refreshToken = await _readSecret('sync.provider.refreshToken');
    final oauthClientSecret =
        await _readSecret('sync.provider.oauthClientSecret');
    return connection.copyWith(
      secret: secret,
      sessionToken: sessionToken,
      refreshToken: refreshToken,
      oauthClientSecret: oauthClientSecret,
    );
  }

  Future<void> saveSyncConnection(SyncConnection connection) =>
      saveProviderConnection(connection, setAsActive: true);

  Future<void> saveProviderConnection(
    SyncConnection connection, {
    bool setAsActive = true,
  }) async {
    final prefix = 'sync.provider.${connection.type.name}';
    final allRaw = _preferences.getString(_syncConnectionsKey);
    final allMap = allRaw == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(allRaw) as Map);
    allMap[connection.type.name] = connection.toJson();
    await _preferences.setString(_syncConnectionsKey, jsonEncode(allMap));
    await _writeSecret('$prefix.secret', connection.secret);
    await _writeSecret('$prefix.sessionToken', connection.sessionToken);
    await _writeSecret('$prefix.refreshToken', connection.refreshToken);
    await _writeSecret(
      '$prefix.oauthClientSecret',
      connection.oauthClientSecret,
    );

    if (setAsActive) {
      await _preferences.setString(_syncKey, jsonEncode(connection.toJson()));
      await _writeSecret('sync.provider.secret', connection.secret);
      await _writeSecret(
        'sync.provider.sessionToken',
        connection.sessionToken,
      );
      await _writeSecret(
        'sync.provider.refreshToken',
        connection.refreshToken,
      );
      await _writeSecret(
        'sync.provider.oauthClientSecret',
        connection.oauthClientSecret,
      );
    }
  }

  Future<Map<SyncProviderType, SyncConnection>> loadAllSyncConnections() async {
    final result = <SyncProviderType, SyncConnection>{};
    final allRaw = _preferences.getString(_syncConnectionsKey);
    if (allRaw != null) {
      try {
        final decoded = jsonDecode(allRaw) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          if (entry.value is! Map) continue;
          final conn = SyncConnection.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
          final prefix = 'sync.provider.${conn.type.name}';
          result[conn.type] = conn.copyWith(
            secret: await _readSecret('$prefix.secret'),
            sessionToken: await _readSecret('$prefix.sessionToken'),
            refreshToken: await _readSecret('$prefix.refreshToken'),
            oauthClientSecret: await _readSecret('$prefix.oauthClientSecret'),
          );
        }
      } on Object {
        // Ignore malformed multi-provider cache and fall back to legacy single key.
      }
    }
    final legacy = await loadSyncConnection();
    if (legacy != null && !result.containsKey(legacy.type)) {
      result[legacy.type] = legacy;
    }
    return result;
  }

  static bool isSyncConnectionConfigured(SyncConnection connection) =>
      switch (connection.type) {
        SyncProviderType.webdav => connection.endpoint.trim().isNotEmpty,
        SyncProviderType.s3 => connection.endpoint.trim().isNotEmpty &&
            (connection.bucket?.trim().isNotEmpty ?? false) &&
            (connection.accessKeyId?.trim().isNotEmpty ?? false) &&
            (connection.secret?.isNotEmpty ?? false),
        SyncProviderType.githubGist => connection.secret?.isNotEmpty ?? false,
        SyncProviderType.googleDrive ||
        SyncProviderType.oneDrive =>
          (connection.secret?.isNotEmpty ?? false) ||
              (connection.refreshToken?.isNotEmpty ?? false),
      };

  Future<List<SyncConnection>> loadEnabledSyncConnections() async {
    final all = await loadAllSyncConnections();
    return all.values
        .where((c) => c.enabled && isSyncConnectionConfigured(c))
        .toList(growable: false);
  }

  Map<String, dynamic> _readTargetMap(String key) {
    final raw = _preferences.getString(key);
    if (raw == null) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, dynamic>{};
      if (decoded['targets'] is Map) {
        return Map<String, dynamic>.from(decoded['targets'] as Map);
      }
      final legacyTarget = decoded['target']?.toString() ?? '';
      if (legacyTarget.isNotEmpty) {
        return <String, dynamic>{
          legacyTarget: Map<String, dynamic>.from(decoded),
        };
      }
    } on Object {
      // Ignore malformed stored sync metadata.
    }
    return <String, dynamic>{};
  }

  Future<SyncVersionCheckpoint?> loadSyncVersionCheckpoint({
    String? target,
  }) async {
    final map = _readTargetMap(_syncVersionKey);
    if (map.isEmpty) return null;
    final entry = target != null
        ? map[target]
        : (map.length == 1 ? map.values.first : map.values.last);
    if (entry is! Map) return null;
    try {
      final checkpoint = SyncVersionCheckpoint.fromJson(
        Map<String, dynamic>.from(entry),
      );
      return checkpoint.target.isEmpty ||
              checkpoint.version < 0 ||
              checkpoint.vaultFingerprint.isEmpty
          ? null
          : checkpoint;
    } on Object {
      return null;
    }
  }

  Future<void> saveSyncVersionCheckpoint(
    SyncVersionCheckpoint checkpoint,
  ) {
    final map = _readTargetMap(_syncVersionKey);
    map[checkpoint.target] = checkpoint.toJson();
    return _preferences.setString(
      _syncVersionKey,
      jsonEncode({'targets': map}),
    );
  }

  Future<void> clearSyncVersionCheckpoint({String? target}) {
    if (target == null) return _preferences.remove(_syncVersionKey);
    final map = _readTargetMap(_syncVersionKey)..remove(target);
    if (map.isEmpty) return _preferences.remove(_syncVersionKey);
    return _preferences.setString(
      _syncVersionKey,
      jsonEncode({'targets': map}),
    );
  }

  // Contains only an encrypted replica/baseline bundle, never plaintext secrets.
  Future<Map<String, dynamic>?> loadPendingSyncReplica({
    String? target,
  }) async {
    final map = _readTargetMap(_syncReplicaKey);
    if (map.isEmpty) return null;
    final entry = target != null
        ? map[target]
        : (map.length == 1 ? map.values.first : map.values.last);
    return entry is Map ? Map<String, dynamic>.from(entry) : null;
  }

  Future<void> savePendingSyncReplica(Map<String, dynamic> value) {
    final target = value['target']?.toString() ?? '';
    if (target.isEmpty) {
      return _preferences.setString(_syncReplicaKey, jsonEncode(value));
    }
    final map = _readTargetMap(_syncReplicaKey);
    map[target] = value;
    return _preferences.setString(
      _syncReplicaKey,
      jsonEncode({'targets': map}),
    );
  }

  Future<void> clearPendingSyncReplica({String? target}) {
    if (target == null) return _preferences.remove(_syncReplicaKey);
    final map = _readTargetMap(_syncReplicaKey)..remove(target);
    if (map.isEmpty) return _preferences.remove(_syncReplicaKey);
    return _preferences.setString(
      _syncReplicaKey,
      jsonEncode({'targets': map}),
    );
  }

  Future<String?> readMasterPassword() => _readSecret(_masterPasswordKey);
  Future<void> saveMasterPassword(String? value) =>
      _writeSecret(_masterPasswordKey, value);
  Future<String?> readAiApiKey() => _readSecret(_aiApiKey);
  Future<void> saveAiApiKey(String? value) => _writeSecret(_aiApiKey, value);

  Future<String> readOrCreateDeviceId() async {
    final existing = _preferences.getString(_deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final created = const Uuid().v4();
    await _preferences.setString(_deviceIdKey, created);
    return created;
  }

  Future<void> _writeSecret(String key, String? value) async {
    final cached = _secretsCache;
    if (value == null || value.isEmpty) {
      if (cached != null && !cached.containsKey(key)) return;
      cached?.remove(key);
      await _secureStorage.delete(key: key);
    } else {
      if (cached != null && cached[key] == value) return;
      cached?[key] = value;
      await _secureStorage.write(key: key, value: value);
    }
  }
}
