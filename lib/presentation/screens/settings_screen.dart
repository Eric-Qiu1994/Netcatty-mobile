import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../application/auto_sync_controller.dart';
import '../../application/settings_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/settings.dart';
import '../../domain/models/vault.dart';
import '../../infrastructure/storage/background_image_service.dart';
import '../../infrastructure/storage/vault_repository.dart';
import '../../infrastructure/storage/vault_export_service.dart';
import '../../infrastructure/http_client_provider.dart';
import '../../infrastructure/sync/cloud_oauth_service.dart';
import '../../infrastructure/sync/cloud_sync_service.dart';
import '../../infrastructure/sync/sync_safety.dart';
import '../../infrastructure/sync/github_auth_service.dart';
import '../../infrastructure/update_check_service.dart';
import '../theme.dart';
import '../localization/localized_widgets.dart';
import '../widgets/keychain_sheet.dart';
import '../widgets/custom_background.dart';
import '../widgets/ai_providers_page.dart';
import '../widgets/github_manual_config.dart';

part 'settings_screen_dialogs.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final Future<PackageInfo> _packageInfo;
  late final UpdateCheckService _updateCheckService;
  final _backgroundImageService = BackgroundImageService();
  late Future<UpdateCheckResult> _updateCheck;
  final endpoint = TextEditingController();
  final username = TextEditingController();
  final providerSecret = TextEditingController();
  final resourceId = TextEditingController();
  final s3Region = TextEditingController(text: 'us-east-1');
  final s3Bucket = TextEditingController();
  final s3AccessKeyId = TextEditingController();
  final s3SessionToken = TextEditingController();
  final s3Prefix = TextEditingController();
  final oauthClientId = TextEditingController();
  final oauthClientSecret = TextEditingController();
  final oauthRefreshToken = TextEditingController();
  final masterPassword = TextEditingController();
  var provider = SyncProviderType.webdav;
  var providerEnabled = false;
  Map<SyncProviderType, SyncConnection> _providerConnections = {};
  int? _tokenExpiresAt;
  var s3ForcePathStyle = true;
  var s3AllowInsecure = false;
  var themeMode = 'dark';
  var uiThemeId = 'tokyo-night';
  var terminalFontSize = 14.0;
  var snippetsFontSize = 14.0;
  var settingsFontSize = 14.0;
  var syncFontSize = 14.0;
  var settingsCompactness = 'normal';
  var syncCompactness = 'normal';
  var snippetsCompactness = 'normal';
  var snippetsViewMode = 'default';
  var sftpSyntaxHighlight = true;
  var terminalSecureKeyboard = false;
  var terminalTapToShowKeyboard = true;
  var confirmBeforeMultiLinePaste = true;
  var customBackgroundEnabled = false;
  var customBackgroundPath = '';
  var customBackgroundOpacity = 0.35;
  var customBackgroundAlignment = 'center';
  var customBackgroundScope = 'global';
  var _persistedBackgroundPath = '';
  var _savingTerminalSecureKeyboard = false;
  var autoSyncEnabled = false;
  var _savingAutoSync = false;
  var language = 'zh-CN';
  var _loaded = false;
  var _busy = false;
  var _checkingSyncVersions = false;
  String? _githubUser;
  CloudSyncVersions? _syncVersions;
  Object? _syncVersionsError;

  @override
  void initState() {
    super.initState();
    _applySettingsToForm(ref.read(settingsControllerProvider));
    _packageInfo = PackageInfo.fromPlatform();
    _updateCheckService = UpdateCheckService(
      client: ref.read(httpClientProvider),
    );
    _updateCheck = _checkForUpdates();
  }

  void _applySettingsToForm(AppSettings settings) {
    autoSyncEnabled = settings.autoSyncEnabled;
    themeMode = settings.themeMode;
    uiThemeId = settings.uiThemeId;
    terminalFontSize = settings.terminalFontSize;
    snippetsFontSize = settings.snippetsFontSize;
    settingsFontSize = settings.settingsFontSize;
    syncFontSize = settings.syncFontSize;
    settingsCompactness = settings.settingsCompactness;
    syncCompactness = settings.syncCompactness;
    snippetsCompactness = settings.snippetsCompactness;
    snippetsViewMode = settings.snippetsViewMode;
    sftpSyntaxHighlight = settings.sftpSyntaxHighlight;
    terminalSecureKeyboard = settings.terminalSecureKeyboard;
    terminalTapToShowKeyboard = settings.terminalTapToShowKeyboard;
    confirmBeforeMultiLinePaste = settings.confirmBeforeMultiLinePaste;
    customBackgroundEnabled = settings.customBackgroundEnabled;
    customBackgroundPath = settings.customBackgroundPath;
    customBackgroundOpacity = settings.customBackgroundOpacity;
    customBackgroundAlignment = settings.customBackgroundAlignment;
    customBackgroundScope = settings.customBackgroundScope;
    _persistedBackgroundPath = settings.customBackgroundPath;
    language = settings.language;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _load();
    }
  }

  @override
  void dispose() {
    if (customBackgroundPath.isNotEmpty &&
        customBackgroundPath != _persistedBackgroundPath) {
      unawaited(_backgroundImageService.remove(customBackgroundPath));
    }
    _updateCheckService.close();
    endpoint.dispose();
    username.dispose();
    providerSecret.dispose();
    resourceId.dispose();
    s3Region.dispose();
    s3Bucket.dispose();
    s3AccessKeyId.dispose();
    s3SessionToken.dispose();
    s3Prefix.dispose();
    oauthClientId.dispose();
    oauthClientSecret.dispose();
    oauthRefreshToken.dispose();
    masterPassword.dispose();
    super.dispose();
  }

  VoidCallback? _refreshCloudSyncPage;
  bool _inCloudSyncRefresh = false;

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    final refresh = _refreshCloudSyncPage;
    if (refresh != null && !_inCloudSyncRefresh) {
      _inCloudSyncRefresh = true;
      try {
        refresh();
      } finally {
        _inCloudSyncRefresh = false;
      }
    }
  }

  Future<void> _load() async {
    final repository = ref.read(vaultRepositoryProvider);
    final results = await Future.wait<Object?>([
      repository.loadSyncConnection(),
      repository.loadAllSyncConnections(),
      repository.loadSettings(),
      repository.readMasterPassword(),
    ]);
    final sync = results[0] as SyncConnection?;
    final allConnections = results[1]! as Map<SyncProviderType, SyncConnection>;
    final settings = results[2]! as AppSettings;
    final savedMasterPassword = (results[3] as String?) ?? '';
    if (!mounted) return;
    final initialProvider = sync?.type ?? SyncProviderType.webdav;
    _providerConnections = Map<SyncProviderType, SyncConnection>.from(
      allConnections,
    );
    _applyConnectionToForm(
      initialProvider,
      sync ?? _providerConnections[initialProvider],
    );
    masterPassword.text = savedMasterPassword;
    autoSyncEnabled = settings.autoSyncEnabled;
    themeMode = settings.themeMode;
    uiThemeId = settings.uiThemeId;
    terminalFontSize = settings.terminalFontSize;
    snippetsFontSize = settings.snippetsFontSize;
    settingsFontSize = settings.settingsFontSize;
    syncFontSize = settings.syncFontSize;
    settingsCompactness = settings.settingsCompactness;
    syncCompactness = settings.syncCompactness;
    snippetsCompactness = settings.snippetsCompactness;
    snippetsViewMode = settings.snippetsViewMode;
    sftpSyntaxHighlight = settings.sftpSyntaxHighlight;
    terminalSecureKeyboard = settings.terminalSecureKeyboard;
    terminalTapToShowKeyboard = settings.terminalTapToShowKeyboard;
    confirmBeforeMultiLinePaste = settings.confirmBeforeMultiLinePaste;
    customBackgroundEnabled = settings.customBackgroundEnabled;
    customBackgroundPath = settings.customBackgroundPath;
    customBackgroundOpacity = settings.customBackgroundOpacity;
    customBackgroundAlignment = settings.customBackgroundAlignment;
    customBackgroundScope = settings.customBackgroundScope;
    _persistedBackgroundPath = settings.customBackgroundPath;
    language = settings.language;
    if (mounted) {
      setState(() => provider = initialProvider);
    }
  }

  void _applyConnectionToForm(
    SyncProviderType type,
    SyncConnection? conn,
  ) {
    endpoint.text = conn?.endpoint ?? '';
    username.text = conn?.username ?? '';
    providerSecret.text = conn?.secret ?? '';
    resourceId.text = conn?.resourceId ?? '';
    s3Region.text =
        conn?.region?.isNotEmpty == true ? conn!.region! : 'us-east-1';
    s3Bucket.text = conn?.bucket ?? '';
    s3AccessKeyId.text = conn?.accessKeyId ?? '';
    s3SessionToken.text = conn?.sessionToken ?? '';
    s3Prefix.text = conn?.prefix ?? '';
    s3ForcePathStyle = conn?.forcePathStyle ?? true;
    s3AllowInsecure = conn?.allowInsecure ?? false;
    oauthClientId.text = conn?.oauthClientId ?? '';
    oauthClientSecret.text = conn?.oauthClientSecret ?? '';
    oauthRefreshToken.text = conn?.refreshToken ?? '';
    _tokenExpiresAt = conn?.tokenExpiresAt;
    providerEnabled = conn?.enabled ?? false;
    _githubUser = (type == SyncProviderType.githubGist ||
            type == SyncProviderType.googleDrive ||
            type == SyncProviderType.oneDrive)
        ? conn?.username
        : null;
  }

  SyncConnection _buildConnectionFromForm(SyncProviderType type) {
    final isOAuthAccount = type == SyncProviderType.githubGist ||
        type == SyncProviderType.googleDrive ||
        type == SyncProviderType.oneDrive;
    return SyncConnection(
      type: type,
      endpoint: endpoint.text.trim(),
      username: isOAuthAccount
          ? _githubUser
          : type == SyncProviderType.webdav
              ? username.text.trim()
              : null,
      secret: providerSecret.text,
      resourceId: isOAuthAccount ? resourceId.text.trim() : null,
      region: type == SyncProviderType.s3 ? s3Region.text.trim() : null,
      bucket: type == SyncProviderType.s3 ? s3Bucket.text.trim() : null,
      accessKeyId:
          type == SyncProviderType.s3 ? s3AccessKeyId.text.trim() : null,
      sessionToken:
          type == SyncProviderType.s3 ? s3SessionToken.text.trim() : null,
      prefix: type == SyncProviderType.s3 ? s3Prefix.text.trim() : null,
      forcePathStyle: s3ForcePathStyle,
      allowInsecure: s3AllowInsecure,
      oauthClientId: (type == SyncProviderType.googleDrive ||
              type == SyncProviderType.oneDrive)
          ? oauthClientId.text.trim()
          : null,
      oauthClientSecret: type == SyncProviderType.googleDrive
          ? oauthClientSecret.text.trim()
          : null,
      refreshToken: (type == SyncProviderType.googleDrive ||
              type == SyncProviderType.oneDrive)
          ? oauthRefreshToken.text.trim()
          : null,
      tokenExpiresAt: (type == SyncProviderType.googleDrive ||
              type == SyncProviderType.oneDrive)
          ? _tokenExpiresAt
          : null,
      enabled: providerEnabled,
    );
  }

  static VisualDensity _visualDensityFor(String mode) => switch (mode) {
        'compact' => const VisualDensity(horizontal: -2, vertical: -4),
        'comfortable' => const VisualDensity(horizontal: 1, vertical: 2),
        _ => VisualDensity.standard,
      };

  static ListTileThemeData _listTileThemeFor(String mode) => switch (mode) {
        'compact' => const ListTileThemeData(
            dense: true,
            minTileHeight: 36,
            minVerticalPadding: 2,
            visualDensity: VisualDensity(horizontal: -2, vertical: -4),
          ),
        'comfortable' => const ListTileThemeData(
            dense: false,
            minVerticalPadding: 12,
            visualDensity: VisualDensity(horizontal: 1, vertical: 2),
          ),
        _ => const ListTileThemeData(
            dense: false,
            minVerticalPadding: 6,
            visualDensity: VisualDensity.standard,
          ),
      };

  static InputDecorationTheme? _inputThemeFor(String mode) => switch (mode) {
        'compact' => const InputDecorationTheme(
            isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          ),
        'comfortable' => const InputDecorationTheme(
            isDense: false,
            contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          ),
        _ => null,
      };

  @override
  Widget build(BuildContext context) => _buildSettings(
        context,
        ref.watch(autoSyncControllerProvider),
      );

  Widget _buildSettings(
    BuildContext context,
    AutoSyncState autoSyncState,
  ) {
    final colors = Theme.of(context).colorScheme;
    final brightness = themeMode == 'light'
        ? Brightness.light
        : themeMode == 'dark'
            ? Brightness.dark
            : MediaQuery.platformBrightnessOf(context);
    final selectedTheme = NetcattyTheme.resolve(brightness, uiThemeId);
    final enabledProviders = _providerConnections.values
        .where(
            (c) => c.enabled && VaultRepository.isSyncConnectionConfigured(c))
        .toList();
    final syncLabel = enabledProviders.length > 1
        ? '已启用 ${enabledProviders.length} 项'
        : switch (provider) {
            SyncProviderType.webdav =>
              endpoint.text.trim().isEmpty ? '未配置' : 'WebDAV',
            SyncProviderType.githubGist =>
              providerSecret.text.isEmpty ? '未登录' : 'GitHub',
            SyncProviderType.s3 => s3Bucket.text.trim().isEmpty ? '未配置' : 'S3',
            SyncProviderType.googleDrive =>
              providerSecret.text.isEmpty ? '未登录' : 'Google Drive',
            SyncProviderType.oneDrive =>
              providerSecret.text.isEmpty ? '未登录' : 'OneDrive',
          };

    const zhLabel = '简体中文';
    final media = MediaQuery.of(context);
    final settingsScale = compactnessScale(settingsCompactness);
    return MediaQuery(
      data: media.copyWith(
        textScaler: TextScaler.linear(settingsFontSize / 14.0),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(
          visualDensity: _visualDensityFor(settingsCompactness),
          listTileTheme: _listTileThemeFor(settingsCompactness),
        ),
        child: SafeArea(
          child: Scaffold(
            appBar: AppBar(
              title: const LText('设置'),
              centerTitle: true,
            ),
            body: ListView(
              padding: EdgeInsets.fromLTRB(
                16 * settingsScale,
                8 * settingsScale,
                16 * settingsScale,
                28 * settingsScale,
              ),
              children: [
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 16 * settingsScale,
                    vertical: 14 * settingsScale,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          Icons.pets,
                          color: colors.primary,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Netcatty Mobile',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                            const SizedBox(height: 2),
                            FutureBuilder<PackageInfo>(
                              future: _packageInfo,
                              builder: (context, snapshot) => LText(
                                snapshot.hasData
                                    ? 'v${snapshot.data!.version} · GPL-3.0-or-later'
                                    : 'GPL-3.0-or-later',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                _sectionLabel('通用'),
                _groupedCard([
                  _settingsTile(
                    icon: Icons.palette_outlined,
                    title: '外观',
                    trailingText: selectedTheme.name,
                    onTap: _openAppearancePage,
                  ),
                  _settingsTile(
                    icon: Icons.terminal_outlined,
                    title: '终端与连接',
                    trailingText: '${terminalFontSize.toStringAsFixed(0)} pt',
                    onTap: _openTerminalPage,
                  ),
                  _settingsTile(
                    icon: Icons.translate_outlined,
                    title: '语言',
                    trailingText: language == 'en' ? 'English' : zhLabel,
                    onTap: _selectLanguage,
                  ),
                ]),
                _sectionLabel('数据'),
                _groupedCard([
                  _settingsTile(
                    icon: Icons.cloud_outlined,
                    title: '云同步',
                    trailingText: syncLabel,
                    onTap: () => _openCloudSyncPage(autoSyncState),
                  ),
                  _settingsTile(
                    icon: Icons.vpn_key_outlined,
                    title: 'SSH 密钥库',
                    onTap: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      useSafeArea: true,
                      builder: (_) => const KeychainSheet(),
                    ),
                  ),
                  _settingsTile(
                    icon: Icons.upload_outlined,
                    title: '导入 Netcatty JSON',
                    showChevron: false,
                    onTap: _import,
                  ),
                  _settingsTile(
                    icon: Icons.download_outlined,
                    title: '导出保险库 JSON',
                    subtitle: '导出包含凭据，请妥善保存',
                    showChevron: false,
                    onTap: _export,
                  ),
                ]),
                _sectionLabel('Catty Agent'),
                _groupedCard([
                  _settingsTile(
                    icon: Icons.auto_awesome_outlined,
                    title: '管理多个 AI 服务商',
                    onTap: _openAiProviders,
                  ),
                ]),
                _sectionLabel('安全与关于'),
                _groupedCard([
                  const ListTile(
                    leading: Icon(Icons.security),
                    title: LText('系统安全存储'),
                    subtitle: LText('Android Keystore / iOS Keychain'),
                  ),
                  const ListTile(
                    leading: Icon(Icons.fingerprint),
                    title: LText('服务器身份验证'),
                    subtitle: LText('每次首次连接显示 SHA-256 主机指纹'),
                  ),
                  _updateCheckTile(),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String title) {
    final scale = compactnessScale(settingsCompactness);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        6 * scale,
        20 * scale,
        6 * scale,
        8 * scale,
      ),
      child: LText(
        title,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _groupedCard(List<Widget> children) {
    final colors = Theme.of(context).colorScheme;
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      items.add(children[i]);
      if (i < children.length - 1) {
        items.add(
          Divider(
            height: 1,
            indent: 54,
            color: colors.outlineVariant.withValues(alpha: .35),
          ),
        );
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: items),
    );
  }

  Widget _settingsTile({
    required IconData icon,
    required String title,
    String? subtitle,
    String? trailingText,
    bool showChevron = true,
    required VoidCallback onTap,
  }) {
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(icon, color: colors.onSurfaceVariant),
      title: LText(title),
      subtitle: subtitle == null ? null : LText(subtitle),
      trailing: (trailingText == null && !showChevron)
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (trailingText != null)
                  LText(
                    trailingText,
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 14,
                    ),
                  ),
                if (showChevron) ...[
                  if (trailingText != null) const SizedBox(width: 4),
                  Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
                ],
              ],
            ),
      onTap: onTap,
    );
  }

  Future<void> _selectLanguage() async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            ListTile(
              title: const LText('简体中文'),
              trailing: language == 'zh-CN' ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, 'zh-CN'),
            ),
            ListTile(
              title: const LText('English'),
              trailing: language == 'en' ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, 'en'),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || chosen == language || !mounted) return;
    setState(() => language = chosen);
    await _saveAppearance();
  }

  Future<void> _openAppearancePage() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => StatefulBuilder(
          builder: (context, setPageState) {
            final brightness = themeMode == 'light'
                ? Brightness.light
                : themeMode == 'dark'
                    ? Brightness.dark
                    : MediaQuery.platformBrightnessOf(context);
            final selected = NetcattyTheme.resolve(brightness, uiThemeId);
            return Scaffold(
              appBar: AppBar(title: const LText('外观')),
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(
                                value: 'dark',
                                label: LText('深色'),
                                icon: Icon(Icons.dark_mode_outlined),
                              ),
                              ButtonSegment(
                                value: 'light',
                                label: LText('浅色'),
                                icon: Icon(Icons.light_mode_outlined),
                              ),
                              ButtonSegment(
                                value: 'system',
                                label: LText('系统'),
                                icon: Icon(Icons.brightness_auto_outlined),
                              ),
                            ],
                            selected: {themeMode},
                            onSelectionChanged: (value) {
                              setState(() => themeMode = value.first);
                              setPageState(() {});
                            },
                          ),
                          const SizedBox(height: 12),
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: CircleAvatar(
                              backgroundColor: selected.background,
                              child: Icon(
                                Icons.palette_outlined,
                                color: selected.primary,
                              ),
                            ),
                            title: const LText('界面主题'),
                            subtitle: LText(
                              '${selected.name} · ${NetcattyTheme.presets(brightness).length} 种可选',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () async {
                              await _selectTheme(brightness);
                              if (context.mounted) setPageState(() {});
                            },
                          ),
                          SwitchListTile(
                            key: const ValueKey('custom-background-switch'),
                            contentPadding: EdgeInsets.zero,
                            title: const LText('自定义背景'),
                            subtitle: LText(
                              customBackgroundPath.isEmpty
                                  ? '选择图片后可调整显示效果'
                                  : '背景图片已保存到 App 本地目录',
                            ),
                            value: customBackgroundEnabled,
                            onChanged: (value) async {
                              if (value && customBackgroundPath.isEmpty) {
                                await _pickBackgroundImage();
                                if (context.mounted) setPageState(() {});
                                return;
                              }
                              if (mounted) {
                                setState(() => customBackgroundEnabled = value);
                                setPageState(() {});
                              }
                            },
                          ),
                          if (customBackgroundEnabled) ...[
                            SegmentedButton<String>(
                              key: const ValueKey('custom-background-scope'),
                              expandedInsets: EdgeInsets.zero,
                              segments: const [
                                ButtonSegment(
                                  value: 'global',
                                  icon: Icon(Icons.layers_outlined),
                                  label: LText('全局背景'),
                                ),
                                ButtonSegment(
                                  value: 'terminal',
                                  icon: Icon(Icons.terminal_outlined),
                                  label: LText('仅终端'),
                                ),
                              ],
                              selected: {customBackgroundScope},
                              onSelectionChanged: (value) {
                                setState(
                                  () => customBackgroundScope = value.first,
                                );
                                setPageState(() {});
                              },
                            ),
                            const SizedBox(height: 6),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: LText(
                                customBackgroundScope == 'global'
                                    ? '背景应用到所有页面、顶部栏和底部导航栏'
                                    : '背景仅应用到终端页面',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                            const SizedBox(height: 10),
                            _backgroundPreview(),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    key: const ValueKey(
                                      'custom-background-picker',
                                    ),
                                    onPressed: () async {
                                      await _pickBackgroundImage();
                                      if (context.mounted) setPageState(() {});
                                    },
                                    icon: const Icon(Icons.image_outlined),
                                    label: LText(
                                      customBackgroundPath.isEmpty
                                          ? '选择背景图片'
                                          : '更换背景图片',
                                    ),
                                  ),
                                ),
                                if (customBackgroundPath.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  IconButton.outlined(
                                    key: const ValueKey(
                                      'custom-background-remove',
                                    ),
                                    tooltip: localized('移除背景图片'),
                                    onPressed: () async {
                                      await _removeBackgroundImage();
                                      if (context.mounted) setPageState(() {});
                                    },
                                    icon: const Icon(Icons.delete_outline),
                                  ),
                                ],
                              ],
                            ),
                            Row(
                              children: [
                                const LText('背景不透明度'),
                                Expanded(
                                  child: Slider(
                                    key: const ValueKey(
                                      'custom-background-opacity',
                                    ),
                                    value: customBackgroundOpacity,
                                    min: 0.05,
                                    max: 1,
                                    divisions: 19,
                                    label:
                                        '${(customBackgroundOpacity * 100).round()}%',
                                    onChanged: (value) {
                                      setState(
                                        () => customBackgroundOpacity = value,
                                      );
                                      setPageState(() {});
                                    },
                                  ),
                                ),
                                SizedBox(
                                  width: 42,
                                  child: LText(
                                    '${(customBackgroundOpacity * 100).round()}%',
                                    textAlign: TextAlign.end,
                                  ),
                                ),
                              ],
                            ),
                            DropdownButtonFormField<String>(
                              key: ValueKey(
                                'custom-background-alignment-$customBackgroundAlignment',
                              ),
                              initialValue: customBackgroundAlignment,
                              decoration: LInputDecoration(labelText: '背景对齐方式'),
                              items: [
                                for (final value
                                    in supportedCustomBackgroundAlignments)
                                  DropdownMenuItem(
                                    value: value,
                                    child: LText(
                                      _backgroundAlignmentLabel(value),
                                    ),
                                  ),
                              ],
                              onChanged: (value) {
                                if (value != null) {
                                  setState(
                                    () => customBackgroundAlignment = value,
                                  );
                                  setPageState(() {});
                                }
                              },
                            ),
                          ],
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              const LText('片段页面字号'),
                              Expanded(
                                child: Slider(
                                  value: snippetsFontSize,
                                  min: minUiFontSize,
                                  max: maxUiFontSize,
                                  divisions: 12,
                                  label: snippetsFontSize.toStringAsFixed(0),
                                  onChanged: (value) {
                                    setState(() => snippetsFontSize = value);
                                    setPageState(() {});
                                  },
                                ),
                              ),
                              LText(
                                  '${snippetsFontSize.toStringAsFixed(0)} pt'),
                            ],
                          ),
                          Row(
                            children: [
                              const LText('设置页面字号'),
                              Expanded(
                                child: Slider(
                                  value: settingsFontSize,
                                  min: minUiFontSize,
                                  max: maxUiFontSize,
                                  divisions: 12,
                                  label: settingsFontSize.toStringAsFixed(0),
                                  onChanged: (value) {
                                    setState(() => settingsFontSize = value);
                                    setPageState(() {});
                                  },
                                ),
                              ),
                              LText(
                                  '${settingsFontSize.toStringAsFixed(0)} pt'),
                            ],
                          ),
                          Row(
                            children: [
                              const LText('云同步字号'),
                              Expanded(
                                child: Slider(
                                  value: syncFontSize,
                                  min: minUiFontSize,
                                  max: maxUiFontSize,
                                  divisions: 12,
                                  label: syncFontSize.toStringAsFixed(0),
                                  onChanged: (value) {
                                    setState(() => syncFontSize = value);
                                    setPageState(() {});
                                  },
                                ),
                              ),
                              LText('${syncFontSize.toStringAsFixed(0)} pt'),
                            ],
                          ),
                          const Divider(height: 20),
                          _compactnessPicker(
                            label: '设置界面紧凑度',
                            value: settingsCompactness,
                            onChanged: (value) {
                              setState(() => settingsCompactness = value);
                              setPageState(() {});
                            },
                          ),
                          const SizedBox(height: 10),
                          _compactnessPicker(
                            label: '云同步紧凑度',
                            value: syncCompactness,
                            onChanged: (value) {
                              setState(() => syncCompactness = value);
                              setPageState(() {});
                            },
                          ),
                          const SizedBox(height: 10),
                          _compactnessPicker(
                            label: '命令片段紧凑度',
                            value: snippetsCompactness,
                            onChanged: (value) {
                              setState(() => snippetsCompactness = value);
                              setPageState(() {});
                            },
                          ),
                          const SizedBox(height: 10),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const LText('命令片段样式'),
                              const SizedBox(height: 6),
                              SizedBox(
                                width: double.infinity,
                                child: SegmentedButton<String>(
                                  segments: const [
                                    ButtonSegment(
                                      value: 'default',
                                      label: LText('默认'),
                                    ),
                                    ButtonSegment(
                                      value: 'compactGrid',
                                      label: LText('小方块'),
                                    ),
                                    ButtonSegment(
                                      value: 'list',
                                      label: LText('列表'),
                                    ),
                                  ],
                                  selected: {snippetsViewMode},
                                  onSelectionChanged: (selection) {
                                    setState(
                                      () => snippetsViewMode = selection.first,
                                    );
                                    setPageState(() {});
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: _saveAppearance,
                              child: const LText('保存外观设置'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openTerminalPage() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => StatefulBuilder(
          builder: (context, setPageState) => Scaffold(
            appBar: AppBar(title: const LText('终端与连接')),
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const LText('终端字号'),
                            Expanded(
                              child: Slider(
                                value: terminalFontSize,
                                min: minTerminalFontSize,
                                max: maxTerminalFontSize,
                                divisions: 18,
                                label: terminalFontSize.toStringAsFixed(0),
                                onChanged: (value) {
                                  setState(() => terminalFontSize = value);
                                  setPageState(() {});
                                },
                              ),
                            ),
                            LText('${terminalFontSize.toStringAsFixed(0)} pt'),
                          ],
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const LText('系统安全键盘'),
                          subtitle: const LText(
                            '使用系统密码键盘并关闭联想学习；终端快捷键仍可输入 Ctrl 组合键',
                          ),
                          value: terminalSecureKeyboard,
                          onChanged: _savingTerminalSecureKeyboard
                              ? null
                              : (value) async {
                                  await _setTerminalSecureKeyboard(value);
                                  if (context.mounted) setPageState(() {});
                                },
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const LText('点击终端弹出键盘'),
                          subtitle: const LText('关闭后仅使用工具栏快捷键输入，避免误触弹出输入法'),
                          value: terminalTapToShowKeyboard,
                          onChanged: (value) {
                            setState(
                              () => terminalTapToShowKeyboard = value,
                            );
                            setPageState(() {});
                          },
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const LText('多行粘贴前二次确认'),
                          subtitle: const LText('粘贴包含换行符的内容时弹窗确认，防止误执行命令'),
                          value: confirmBeforeMultiLinePaste,
                          onChanged: (value) {
                            setState(
                              () => confirmBeforeMultiLinePaste = value,
                            );
                            setPageState(() {});
                          },
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const LText('SFTP 代码高亮'),
                          subtitle: const LText('编辑文件时显示语法颜色'),
                          value: sftpSyntaxHighlight,
                          onChanged: (value) {
                            setState(() => sftpSyntaxHighlight = value);
                            setPageState(() {});
                          },
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: _saveAppearance,
                            child: const LText('保存设置'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openCloudSyncPage(AutoSyncState initialAutoSyncState) async {
    if (providerSecret.text.isNotEmpty &&
        masterPassword.text.isNotEmpty &&
        _syncVersions == null &&
        !_checkingSyncVersions) {
      unawaited(_refreshSyncVersions());
    }
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => Consumer(
            builder: (context, ref, _) {
              final autoSyncState = ref.watch(autoSyncControllerProvider);
              final syncScale = compactnessScale(syncCompactness);
              final media = MediaQuery.of(context);
              return MediaQuery(
                data: media.copyWith(
                  textScaler: TextScaler.linear(syncFontSize / 14.0),
                ),
                child: Theme(
                  data: Theme.of(context).copyWith(
                    visualDensity: _visualDensityFor(syncCompactness),
                    listTileTheme: _listTileThemeFor(syncCompactness),
                    inputDecorationTheme: _inputThemeFor(syncCompactness),
                  ),
                  child: StatefulBuilder(
                    builder: (context, setPageState) {
                      _refreshCloudSyncPage = () {
                        if (context.mounted) setPageState(() {});
                      };
                      return Scaffold(
                    appBar: AppBar(title: const LText('云同步')),
                    body: ListView(
                      padding: EdgeInsets.all(16 * syncScale),
                      children: [
                        Card(
                          child: Padding(
                            padding: EdgeInsets.all(14 * syncScale),
                            child: Column(
                              children: [
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      for (final item in const [
                                        (
                                          SyncProviderType.webdav,
                                          'WebDAV',
                                          Icons.cloud_outlined,
                                        ),
                                        (
                                          SyncProviderType.githubGist,
                                          'GitHub',
                                          Icons.code,
                                        ),
                                        (
                                          SyncProviderType.s3,
                                          'S3',
                                          Icons.storage_outlined,
                                        ),
                                        (
                                          SyncProviderType.googleDrive,
                                          'Google Drive',
                                          Icons.add_to_drive_outlined,
                                        ),
                                        (
                                          SyncProviderType.oneDrive,
                                          'OneDrive',
                                          Icons.cloud_queue_outlined,
                                        ),
                                      ]) ...[
                                        ChoiceChip(
                                          avatar: Icon(item.$3, size: 18),
                                          label: LText(item.$2),
                                          selected: provider == item.$1,
                                          onSelected: (_) async {
                                            await _switchSyncProvider(item.$1);
                                            if (context.mounted) {
                                              setPageState(() {});
                                            }
                                          },
                                        ),
                                        const SizedBox(width: 8),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const LText('启用此同步方式'),
                                  subtitle: const LText('开启后可同时启用多个同步目标'),
                                  value: providerEnabled,
                                  onChanged: (value) async {
                                    setState(() => providerEnabled = value);
                                    setPageState(() {});
                                    await _saveSync(silent: true);
                                  },
                                ),
                                const SizedBox(height: 8),
                                if (provider == SyncProviderType.webdav) ...[
                                  TextField(
                                    controller: endpoint,
                                    keyboardType: TextInputType.url,
                                    decoration: LInputDecoration(
                                      labelText: 'WebDAV 地址',
                                      hintText:
                                          'https://dav.example.com/netcatty',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: username,
                                    decoration:
                                        LInputDecoration(labelText: '用户名'),
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: providerSecret,
                                    obscureText: true,
                                    decoration: LInputDecoration(
                                      labelText: '密码 / 应用密码',
                                    ),
                                  ),
                                ] else if (provider == SyncProviderType.s3) ...[
                                  TextField(
                                    controller: endpoint,
                                    keyboardType: TextInputType.url,
                                    decoration: LInputDecoration(
                                      labelText: 'S3 Endpoint',
                                      hintText: 'https://s3.example.com',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: s3Region,
                                          decoration: LInputDecoration(
                                            labelText: 'Region',
                                            hintText: 'us-east-1',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: TextField(
                                          controller: s3Bucket,
                                          decoration: LInputDecoration(
                                            labelText: 'Bucket',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: s3AccessKeyId,
                                    decoration: LInputDecoration(
                                      labelText: 'Access Key ID',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: providerSecret,
                                    obscureText: true,
                                    onChanged: (_) => setPageState(() {}),
                                    decoration: LInputDecoration(
                                      labelText: 'Secret Access Key',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: s3SessionToken,
                                    obscureText: true,
                                    decoration: LInputDecoration(
                                      labelText: 'Session Token（可选）',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: s3Prefix,
                                    decoration: LInputDecoration(
                                      labelText: '对象前缀（可选）',
                                      hintText: 'netcatty/mobile',
                                    ),
                                  ),
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: const LText('使用路径式访问'),
                                    subtitle:
                                        const LText('兼容 MinIO 等自建 S3，默认开启'),
                                    value: s3ForcePathStyle,
                                    onChanged: (value) {
                                      setState(() => s3ForcePathStyle = value);
                                      setPageState(() {});
                                    },
                                  ),
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: const LText('允许不安全连接'),
                                    subtitle: const LText(
                                      '仅用于 HTTP 或自签名 HTTPS，存在安全风险',
                                    ),
                                    value: s3AllowInsecure,
                                    onChanged: (value) {
                                      setState(() => s3AllowInsecure = value);
                                      setPageState(() {});
                                    },
                                  ),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      onPressed:
                                          _busy ? null : _testS3Connection,
                                      icon: const Icon(
                                        Icons.wifi_tethering_outlined,
                                      ),
                                      label: const LText('测试 S3 连接'),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  _syncVersionsCard(),
                                ] else if (provider ==
                                        SyncProviderType.googleDrive ||
                                    provider == SyncProviderType.oneDrive) ...[
                                  _buildOAuthCloudSection(
                                    isGoogle: provider ==
                                        SyncProviderType.googleDrive,
                                    setPageState: setPageState,
                                  ),
                                ] else ...[
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    leading: CircleAvatar(
                                      child: Icon(
                                        providerSecret.text.isEmpty
                                            ? Icons.login
                                            : Icons.check,
                                      ),
                                    ),
                                    title: LText(
                                      providerSecret.text.isEmpty
                                          ? '尚未登录 GitHub'
                                          : '已连接 GitHub',
                                    ),
                                    subtitle: LText(
                                      _githubUser == null
                                          ? '登录后自动查找或创建 Netcatty Gist'
                                          : '@$_githubUser · 自动同步私有 Gist',
                                    ),
                                  ),
                                  SizedBox(
                                    width: double.infinity,
                                    child: providerSecret.text.isEmpty
                                        ? FilledButton.icon(
                                            onPressed:
                                                _busy ? null : _connectGitHub,
                                            icon: const Icon(Icons.login),
                                            label: const LText('登录 GitHub'),
                                          )
                                        : OutlinedButton.icon(
                                            onPressed:
                                                _busy ? null : _logoutGitHub,
                                            icon: const Icon(Icons.logout),
                                            label: const LText('退出 GitHub'),
                                          ),
                                  ),
                                  const SizedBox(height: 10),
                                  _syncVersionsCard(),
                                  GitHubManualConfig(
                                    resourceId: resourceId,
                                    secret: providerSecret,
                                    onSecretChanged: (_) => setPageState(() {}),
                                  ),
                                ],
                                const SizedBox(height: 10),
                                TextField(
                                  controller: masterPassword,
                                  obscureText: true,
                                  decoration: LInputDecoration(
                                    labelText: 'Netcatty 同步主密码',
                                  ),
                                ),
                                const SizedBox(height: 6),
                                SwitchListTile(
                                  key: const ValueKey('cloud-auto-sync'),
                                  contentPadding: EdgeInsets.zero,
                                  secondary: autoSyncState.syncing
                                      ? const SizedBox.square(
                                          dimension: 24,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.5,
                                          ),
                                        )
                                      : const Icon(Icons.sync_outlined),
                                  title: const LText('自动同步'),
                                  subtitle:
                                      LText(_autoSyncStatus(autoSyncState)),
                                  value: autoSyncEnabled,
                                  onChanged: _busy || _savingAutoSync
                                      ? null
                                      : (value) async {
                                          await _setAutoSync(value);
                                          if (context.mounted) {
                                            setPageState(() {});
                                          }
                                        },
                                ),
                                const SizedBox(height: 14),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    key: const ValueKey('cloud-sync-now'),
                                    onPressed: _busy
                                        ? null
                                        : () async {
                                            await _sync(singleProvider: true);
                                            if (context.mounted) {
                                              setPageState(() {});
                                            }
                                          },
                                    icon: const Icon(Icons.sync_outlined),
                                    label: const LText('同步当前方式'),
                                  ),
                                ),
                                if (_providerConnections.values
                                        .where(
                                          (c) =>
                                              c.enabled &&
                                              VaultRepository
                                                  .isSyncConnectionConfigured(
                                                c,
                                              ),
                                        )
                                        .length >
                                    1) ...[
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      onPressed: _busy
                                          ? null
                                          : () async {
                                              await _sync(
                                                singleProvider: false,
                                              );
                                              if (context.mounted) {
                                                setPageState(() {});
                                              }
                                            },
                                      icon:
                                          const Icon(Icons.cloud_sync_outlined),
                                      label: const LText('同步全部已启用方式'),
                                    ),
                                  ),
                                ],
                                if (_busy)
                                  const Padding(
                                    padding: EdgeInsets.only(top: 12),
                                    child: LinearProgressIndicator(),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    ),
  );
    } finally {
      _refreshCloudSyncPage = null;
    }
  }

  Widget _syncVersionsCard() {
    final colors = Theme.of(context).colorScheme;
    final versions = _syncVersions;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _syncVersionMetric(
                  icon: Icons.smartphone_outlined,
                  label: '本地版本',
                  version: versions?.localVersion,
                  pending: versions?.hasLocalChanges == true,
                ),
              ),
              Container(
                width: 1,
                height: 42,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                color: colors.outlineVariant,
              ),
              Expanded(
                child: _syncVersionMetric(
                  icon: Icons.cloud_outlined,
                  label: '云端版本',
                  version: versions?.cloudVersion,
                ),
              ),
              IconButton(
                tooltip: localized('刷新同步版本'),
                onPressed: _busy ||
                        _checkingSyncVersions ||
                        providerSecret.text.isEmpty
                    ? null
                    : () => _refreshSyncVersions(saveConfiguration: true),
                icon: _checkingSyncVersions
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LText(
            _syncVersionStatus(),
            style: TextStyle(
              color: _syncVersionsError == null
                  ? colors.onSurfaceVariant
                  : colors.error,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _syncVersionMetric({
    required IconData icon,
    required String label,
    required int? version,
    bool pending = false,
  }) =>
      Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(label, style: const TextStyle(fontSize: 12)),
                Row(
                  children: [
                    Text(
                      version == null ? '—' : 'v$version',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (pending) ...[
                      const SizedBox(width: 5),
                      const LText('待同步', style: TextStyle(fontSize: 11)),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      );

  String _syncVersionStatus() {
    if (providerSecret.text.isEmpty) {
      return switch (provider) {
        SyncProviderType.s3 => '填写 S3 凭据后查看同步版本',
        SyncProviderType.googleDrive => '登录 Google Drive 后查看同步版本',
        SyncProviderType.oneDrive => '登录 OneDrive 后查看同步版本',
        _ => '登录 GitHub 后查看同步版本',
      };
    }
    if (_checkingSyncVersions) return '正在读取本地与云端版本…';
    if (_syncVersionsError != null) {
      return '版本信息读取失败：$_syncVersionsError';
    }
    final versions = _syncVersions;
    if (versions == null) return '点按刷新以确认当前同步版本';
    final base = versions.baseVersion;
    if (base == null) {
      if (versions.cloudVersion > 0 && versions.hasLocalChanges) {
        return '本地与云端尚无共同版本，请立即同步';
      }
      if (versions.cloudVersion > 0) return '云端已有版本，建议立即同步';
      if (versions.hasLocalChanges) return '本地数据等待同步';
      return '尚未建立同步版本';
    }
    final cloudChanged = versions.cloudVersion != base;
    if (cloudChanged && versions.hasLocalChanges) {
      return '本地和云端均有更新，请立即同步';
    }
    if (versions.hasLocalChanges) return '本地有待同步的更改';
    if (versions.cloudVersion > base) return '云端有新版本，建议立即同步';
    if (versions.cloudVersion < base) {
      return '云端版本与上次同步记录不一致，请立即同步';
    }
    return '本地与云端版本一致';
  }

  Widget _updateCheckTile() => FutureBuilder<UpdateCheckResult>(
        future: _updateCheck,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const ListTile(
              leading: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              title: LText('正在检查更新'),
              subtitle: LText('正在查询 GitHub 最新 Release'),
            );
          }
          if (snapshot.hasError) {
            return ListTile(
              leading: Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: const LText('检查更新失败'),
              subtitle: LText('${snapshot.error}\n点按重试'),
              isThreeLine: true,
              trailing: const Icon(Icons.refresh),
              onTap: _retryUpdateCheck,
            );
          }

          final result = snapshot.requireData;
          final title = result.updateAvailable
              ? '发现新版本 ${result.latestVersion}'
              : result.isLatest
                  ? '已是最新版本'
                  : '当前为开发版本';
          final subtitle = result.updateAvailable
              ? '当前版本 ${result.currentVersion} · 点按前往下载'
              : result.isLatest
                  ? '当前版本 ${result.currentVersion} · 点按查看最新 Release'
                  : '当前 ${result.currentVersion} · 最新正式版 ${result.latestVersion}';
          final icon = result.updateAvailable
              ? Icons.system_update_alt
              : result.isLatest
                  ? Icons.check_circle_outline
                  : Icons.science_outlined;
          return ListTile(
            leading: Icon(
              icon,
              color: result.updateAvailable
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
            title: LText(title),
            subtitle: LText(subtitle),
            trailing: const Icon(Icons.open_in_new),
            onTap: () => _openLatestRelease(result.releaseUri),
          );
        },
      );

  Future<UpdateCheckResult> _checkForUpdates() async {
    final info = await _packageInfo;
    return _updateCheckService.check(info.version);
  }

  void _retryUpdateCheck() {
    setState(() => _updateCheck = _checkForUpdates());
  }

  Future<void> _openLatestRelease(Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened) _message('无法打开 GitHub Release 页面');
    } on Object {
      _message('无法打开 GitHub Release 页面');
    }
  }

  Future<void> _switchSyncProvider(SyncProviderType nextProvider) async {
    if (nextProvider == provider) return;
    final currentConn = _buildConnectionFromForm(provider);
    _providerConnections[provider] = currentConn;
    final repository = ref.read(vaultRepositoryProvider);
    await repository.saveProviderConnection(currentConn, setAsActive: false);
    final nextConn = _providerConnections[nextProvider];
    setState(() {
      provider = nextProvider;
      _applyConnectionToForm(nextProvider, nextConn);
      _syncVersions = null;
      _syncVersionsError = null;
    });
    if (nextConn != null) {
      await repository.saveProviderConnection(nextConn, setAsActive: true);
    }
    if (providerSecret.text.isNotEmpty && masterPassword.text.isNotEmpty) {
      unawaited(_refreshSyncVersions());
    }
  }

  Future<void> _saveSync({bool silent = false}) async {
    final connection = _buildConnectionFromForm(provider);
    _providerConnections[provider] = connection;
    final repository = ref.read(vaultRepositoryProvider);
    await repository.saveProviderConnection(connection, setAsActive: true);
    await repository.saveMasterPassword(masterPassword.text);
    if (!silent && mounted) setState(() {});
  }

  String _autoSyncStatus(AutoSyncState syncState) {
    if (!syncState.enabled) {
      return '已关闭；开启后会在数据变更、启动和返回前台时自动同步';
    }
    if (syncState.syncing) return '正在同步本地与云端数据…';
    if (syncState.lastError != null) {
      if (NetcattyLocalizations.isEnglish) {
        return 'Last auto-sync failed and will retry: ${syncState.lastError}';
      }
      return '上次自动同步失败，将自动重试：${syncState.lastError}';
    }
    final syncedAt = syncState.lastSyncedAt;
    if (syncedAt != null) {
      final local = syncedAt.toLocal();
      final hour = local.hour.toString().padLeft(2, '0');
      final minute = local.minute.toString().padLeft(2, '0');
      if (NetcattyLocalizations.isEnglish) {
        return 'Last synced at $hour:$minute · syncs about 10 seconds after changes';
      }
      return '最近同步 $hour:$minute · 数据变更后约 10 秒自动同步';
    }
    return '数据变更后自动同步，并在启动、返回前台及每 5 分钟检查云端';
  }

  Future<void> _setAutoSync(bool enabled) async {
    setState(() => _savingAutoSync = true);
    try {
      if (enabled) await _saveSync();
      final repository = ref.read(vaultRepositoryProvider);
      final current = await repository.loadSettings();
      await ref.read(settingsControllerProvider.notifier).update(
            current.copyWith(autoSyncEnabled: enabled),
          );
      if (mounted) setState(() => autoSyncEnabled = enabled);
      _message(enabled ? '自动同步已开启' : '自动同步已关闭');
    } on Object catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _savingAutoSync = false);
    }
  }

  Future<void> _refreshSyncVersions({
    bool saveConfiguration = false,
  }) async {
    if ((provider != SyncProviderType.githubGist &&
            provider != SyncProviderType.s3 &&
            provider != SyncProviderType.googleDrive &&
            provider != SyncProviderType.oneDrive) ||
        providerSecret.text.isEmpty) {
      return;
    }
    if (mounted) {
      setState(() {
        _checkingSyncVersions = true;
        _syncVersionsError = null;
      });
    }
    try {
      if (saveConfiguration) await _saveSync();
      final repository = ref.read(vaultRepositoryProvider);
      final service = CloudSyncService(
        repository,
        client: ref.read(httpClientProvider),
      );
      final vault = await ref.read(vaultControllerProvider.notifier).ready();
      final versions = await service.inspectVersions(vault);
      final updatedConnection = await repository.loadSyncConnection();
      if (mounted) {
        setState(() {
          _syncVersions = versions;
          resourceId.text = updatedConnection?.resourceId ?? resourceId.text;
        });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _syncVersionsError = error);
    } finally {
      if (mounted) setState(() => _checkingSyncVersions = false);
    }
  }

  Future<void> _testS3Connection() async {
    setState(() => _busy = true);
    try {
      await _saveSync();
      final repository = ref.read(vaultRepositoryProvider);
      final connection = await repository.loadSyncConnection();
      if (connection == null) throw StateError('S3 配置未保存');
      final service = CloudSyncService(
        repository,
        client: ref.read(httpClientProvider),
      );
      await service.testS3Connection(connection);
      _message('S3 连接成功');
      await _refreshSyncVersions();
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectGitHub() async {
    setState(() => _busy = true);
    try {
      final auth = GitHubAuthService(client: ref.read(httpClientProvider));
      final authorization = await auth.start();
      if (!mounted) return;
      final token = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _GitHubDeviceFlowDialog(
          authorization: authorization,
          auth: auth,
        ),
      );
      if (token == null || !mounted) return;
      providerSecret.text = token;
      resourceId.clear();
      await _saveSync();
      try {
        final user = await auth.currentUser(token);
        _githubUser = user['login']?.toString();
      } on GitHubAuthNetworkException {
        _githubUser = null;
      }
      await _saveSync();
      if (mounted) setState(() {});
      await _refreshSyncVersions();
      _message('GitHub 登录成功，将自动查找 Netcatty Gist');
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logoutGitHub() async {
    providerSecret.clear();
    resourceId.clear();
    _githubUser = null;
    await _saveSync();
    if (mounted) {
      setState(() {
        _syncVersions = null;
        _syncVersionsError = null;
      });
    }
    _message('已退出 GitHub');
  }

  Widget _buildOAuthCloudSection({
    required bool isGoogle,
    required StateSetter setPageState,
  }) {
    final serviceName = isGoogle ? 'Google Drive' : 'OneDrive';
    final defaultClientId = isGoogle
        ? CloudOAuthService.defaultGoogleClientId
        : CloudOAuthService.defaultOneDriveClientId;
    final connected = providerSecret.text.isNotEmpty;
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: CircleAvatar(
            child: Icon(connected ? Icons.check : Icons.login),
          ),
          title: LText(connected ? '已连接 $serviceName' : '尚未登录 $serviceName'),
          subtitle: LText(
            _githubUser != null && _githubUser!.isNotEmpty
                ? '$_githubUser · 应用专属目录同步'
                : '登录后自动同步应用专属目录中的 netcatty-vault.json',
          ),
        ),
        SizedBox(
          width: double.infinity,
          child: !connected
              ? FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          await _connectOAuthCloud(isGoogle: isGoogle);
                          _refreshCloudSyncPage?.call();
                        },
                  icon: const Icon(Icons.login),
                  label: LText('登录 $serviceName 账户'),
                )
              : OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          await _logoutOAuthCloud(isGoogle: isGoogle);
                          _refreshCloudSyncPage?.call();
                        },
                  icon: const Icon(Icons.logout),
                  label: LText('退出 $serviceName'),
                ),
        ),
        const SizedBox(height: 10),
        _syncVersionsCard(),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const LText('高级与手动配置（Client ID / Token）'),
          children: [
            TextField(
              controller: oauthClientId,
              decoration: LInputDecoration(
                labelText: '$serviceName Client ID',
                hintText: defaultClientId.isNotEmpty
                    ? '留空将使用内置 Client ID'
                    : '填写 OAuth 2.0 Client ID',
              ),
            ),
            if (isGoogle) ...[
              const SizedBox(height: 10),
              TextField(
                controller: oauthClientSecret,
                obscureText: true,
                decoration: LInputDecoration(
                  labelText: 'Google Client Secret（可选）',
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: providerSecret,
              obscureText: true,
              onChanged: (_) => setPageState(() {}),
              decoration: LInputDecoration(labelText: 'Access Token'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: oauthRefreshToken,
              obscureText: true,
              decoration: LInputDecoration(labelText: 'Refresh Token（可选）'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: resourceId,
              decoration: LInputDecoration(labelText: '云端文件 ID（可选，自动发现）'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ],
    );
  }

  Future<void> _connectOAuthCloud({required bool isGoogle}) async {
    final serviceName = isGoogle ? 'Google Drive' : 'OneDrive';
    var clientId = oauthClientId.text.trim().isNotEmpty
        ? oauthClientId.text.trim()
        : (isGoogle
            ? CloudOAuthService.defaultGoogleClientId
            : CloudOAuthService.defaultOneDriveClientId);
    var clientSecret = oauthClientSecret.text.trim().isNotEmpty
        ? oauthClientSecret.text.trim()
        : CloudOAuthService.defaultGoogleClientSecret;
    if (clientId.isEmpty || (isGoogle && clientSecret.isEmpty)) {
      final idController = TextEditingController(text: clientId);
      final secretController = TextEditingController(text: clientSecret);
      final entered = await showDialog<({String id, String secret})>(
        context: context,
        builder: (context) => AlertDialog(
          title: LText('登录 $serviceName 账户'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LText(
                '请输入 $serviceName OAuth 2.0 凭据（授权完成后将自动获取账号与同步参数）：',
              ),
              const SizedBox(height: 10),
              TextField(
                controller: idController,
                decoration: LInputDecoration(
                  labelText: '$serviceName Client ID',
                  hintText: '填写 OAuth 2.0 Client ID',
                ),
              ),
              if (isGoogle) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: secretController,
                  obscureText: true,
                  decoration: LInputDecoration(
                    labelText: 'Google Client Secret（桌面应用必填）',
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const LText('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, (
                id: idController.text.trim(),
                secret: secretController.text.trim(),
              )),
              child: const LText('前往浏览器授权'),
            ),
          ],
        ),
      );
      if (entered == null || entered.id.isEmpty || !mounted) return;
      oauthClientId.text = entered.id;
      if (isGoogle && entered.secret.isNotEmpty) {
        oauthClientSecret.text = entered.secret;
        clientSecret = entered.secret;
      }
      clientId = entered.id;
    }

    setState(() => _busy = true);
    var waitingDialogOpen = false;
    void closeWaitingDialog() {
      if (waitingDialogOpen && mounted) {
        waitingDialogOpen = false;
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    try {
      final auth = CloudOAuthService(client: ref.read(httpClientProvider));
      void onWaiting(
        void Function(String callbackUrl) submitManualUrl,
        void Function() cancel,
      ) {
        if (!mounted) return;
        waitingDialogOpen = true;
        final manualController = TextEditingController();
        unawaited(
          showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (dialogContext) => AlertDialog(
              title: LText('正在等待 $serviceName 授权'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LText(
                    '请在弹出的浏览器中完成登录并同意授权；若浏览器停留在 127.0.0.1 页面未自动返回，请复制浏览器地址栏完整链接并粘贴到下方：',
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: manualController,
                    decoration: LInputDecoration(
                      labelText: '回调链接（可选）',
                      hintText: 'http://127.0.0.1:.../callback?code=...',
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    waitingDialogOpen = false;
                    Navigator.pop(dialogContext);
                    cancel();
                  },
                  child: const LText('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final url = manualController.text.trim();
                    if (url.isEmpty) return;
                    waitingDialogOpen = false;
                    Navigator.pop(dialogContext);
                    submitManualUrl(url);
                  },
                  child: const LText('使用回调链接完成'),
                ),
              ],
            ),
          ).whenComplete(() => waitingDialogOpen = false),
        );
      }

      final tokens = isGoogle
          ? await auth.authorizeGoogle(
              clientId: clientId,
              clientSecret: clientSecret,
              onWaitingForCallback: onWaiting,
              onCodeReceived: closeWaitingDialog,
            )
          : await auth.authorizeOneDrive(
              clientId: clientId,
              onWaitingForCallback: onWaiting,
              onCodeReceived: closeWaitingDialog,
            );
      closeWaitingDialog();
      if (!mounted) return;
      providerSecret.text = tokens.accessToken;
      if (tokens.refreshToken != null && tokens.refreshToken!.isNotEmpty) {
        oauthRefreshToken.text = tokens.refreshToken!;
      }
      _tokenExpiresAt = tokens.expiresAt;
      _githubUser = tokens.accountName;
      resourceId.clear();
      await _saveSync();
      if (mounted) setState(() {});
      if (masterPassword.text.isNotEmpty) {
        await _refreshSyncVersions();
      }
      _message('$serviceName 登录成功');
    } catch (error) {
      closeWaitingDialog();
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logoutOAuthCloud({required bool isGoogle}) async {
    final serviceName = isGoogle ? 'Google Drive' : 'OneDrive';
    providerSecret.clear();
    oauthRefreshToken.clear();
    resourceId.clear();
    _tokenExpiresAt = null;
    _githubUser = null;
    await _saveSync();
    if (mounted) {
      setState(() {
        _syncVersions = null;
        _syncVersionsError = null;
      });
    }
    _message('已退出 $serviceName');
  }

  Future<void> _sync({
    bool confirmShrink = false,
    bool singleProvider = true,
  }) async {
    setState(() => _busy = true);
    try {
      await _saveSync();
      final notifier = ref.read(autoSyncControllerProvider.notifier);
      final result = singleProvider
          ? await notifier.synchronizeProvider(
              _buildConnectionFromForm(provider),
              confirmShrink: confirmShrink,
            )
          : await notifier.synchronizeNow(confirmShrink: confirmShrink);
      _syncVersions = result.versions;
      final updatedConnection =
          await ref.read(vaultRepositoryProvider).loadSyncConnection();
      resourceId.text = updatedConnection?.resourceId ?? resourceId.text;
      if (mounted) setState(() {});
      _message(result.message);
    } on SyncShrinkException catch (error) {
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('确认大量删除'),
          content: Text('$error\n\n仅当你确认这些删除是本人操作时才继续。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消')),
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认删除并同步')),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        await _sync(confirmShrink: true, singleProvider: singleProvider);
      }
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAiProviders() async {
    try {
      final repository = ref.read(vaultRepositoryProvider);
      await repository.aiWorkspace.migrateLegacyProvider(
          await repository.loadSettings(),
          await repository.readAiApiKey() ?? '');
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => AiProvidersPage(workspace: repository.aiWorkspace)));
    } catch (error) {
      if (mounted) _message('$error');
    }
  }

  Widget _backgroundPreview() {
    if (customBackgroundPath.isEmpty) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: AspectRatio(
        aspectRatio: 16 / 7,
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Opacity(
            opacity: customBackgroundOpacity,
            child: Image.file(
              File(customBackgroundPath),
              key: ValueKey('custom-background-preview-$customBackgroundPath'),
              fit: BoxFit.cover,
              alignment: resolveCustomBackgroundAlignment(
                customBackgroundAlignment,
              ),
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => const Center(
                child: LText('背景图片无法读取，请重新选择'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickBackgroundImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: false,
        withReadStream: true,
      );
      if (result == null || result.files.isEmpty) return;
      final selected = result.files.single;
      final stored = await _backgroundImageService.persist(
        sourcePath: selected.path,
        bytes: selected.bytes,
        stream: selected.readStream,
        extension: selected.extension,
      );
      if (customBackgroundPath.isNotEmpty &&
          customBackgroundPath != _persistedBackgroundPath) {
        await _backgroundImageService.remove(customBackgroundPath);
      }
      if (!mounted) {
        await _backgroundImageService.remove(stored);
        return;
      }
      setState(() {
        customBackgroundPath = stored;
        customBackgroundEnabled = true;
      });
    } catch (error) {
      _message('选择背景图片失败：$error');
    }
  }

  Future<void> _removeBackgroundImage() async {
    final staged = customBackgroundPath;
    if (staged.isNotEmpty && staged != _persistedBackgroundPath) {
      await _backgroundImageService.remove(staged);
    }
    if (!mounted) return;
    setState(() {
      customBackgroundPath = '';
      customBackgroundEnabled = false;
    });
  }

  String _backgroundAlignmentLabel(String value) => switch (value) {
        'topLeft' => '左上',
        'topCenter' => '顶部居中',
        'topRight' => '右上',
        'centerLeft' => '左侧居中',
        'centerRight' => '右侧居中',
        'bottomLeft' => '左下',
        'bottomCenter' => '底部居中',
        'bottomRight' => '右下',
        _ => '居中',
      };

  Future<void> _saveAppearance() async {
    final current = ref.read(settingsControllerProvider);
    await ref.read(settingsControllerProvider.notifier).update(
          current.copyWith(
            themeMode: themeMode,
            uiThemeId: uiThemeId,
            terminalFontSize: terminalFontSize,
            snippetsFontSize: snippetsFontSize,
            settingsFontSize: settingsFontSize,
            syncFontSize: syncFontSize,
            settingsCompactness: settingsCompactness,
            syncCompactness: syncCompactness,
            snippetsCompactness: snippetsCompactness,
            snippetsViewMode: snippetsViewMode,
            sftpSyntaxHighlight: sftpSyntaxHighlight,
            terminalSecureKeyboard: terminalSecureKeyboard,
            terminalTapToShowKeyboard: terminalTapToShowKeyboard,
            confirmBeforeMultiLinePaste: confirmBeforeMultiLinePaste,
            customBackgroundEnabled: customBackgroundEnabled,
            customBackgroundPath: customBackgroundPath,
            customBackgroundOpacity: customBackgroundOpacity,
            customBackgroundAlignment: customBackgroundAlignment,
            customBackgroundScope: customBackgroundScope,
            language: language,
          ),
        );
    final previousBackgroundPath = _persistedBackgroundPath;
    _persistedBackgroundPath = customBackgroundPath;
    if (previousBackgroundPath.isNotEmpty &&
        previousBackgroundPath != customBackgroundPath) {
      await _backgroundImageService.remove(previousBackgroundPath);
    }
    _message('外观设置已保存');
  }

  Future<void> _setTerminalSecureKeyboard(bool value) async {
    final previous = terminalSecureKeyboard;
    setState(() {
      terminalSecureKeyboard = value;
      _savingTerminalSecureKeyboard = true;
    });
    try {
      await ref
          .read(settingsControllerProvider.notifier)
          .updateTerminalSecureKeyboard(value);
    } catch (error) {
      if (!mounted) return;
      setState(() => terminalSecureKeyboard = previous);
      _message('安全键盘设置保存失败：$error');
    } finally {
      if (mounted) {
        setState(() => _savingTerminalSecureKeyboard = false);
      }
    }
  }

  Future<void> _selectTheme(Brightness brightness) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => _ThemePicker(
        brightness: brightness,
        selectedId: uiThemeId,
      ),
    );
    if (selected != null && mounted) setState(() => uiThemeId = selected);
  }

  Future<void> _import() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (result == null) return;
    try {
      final file = result.files.single;
      if (file.bytes == null && file.path == null) return;
      if (file.size > 20 * 1024 * 1024) {
        _message('所选导入文件过大（超过 20 MB），已拒绝读取');
        return;
      }
      final bytes = file.bytes ?? await File(file.path!).readAsBytes();
      final vault = VaultData.fromJson(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
      if (!mounted) return;
      final current = ref.read(vaultControllerProvider).data;
      final confirmed = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              icon: const Icon(Icons.warning_amber_outlined),
              title: const LText('确认覆盖本地保险箱？'),
              content: LText(
                '将导入 ${vault.hosts.length} 台主机、${vault.keys.length} 个私钥和 ${vault.snippets.length} 条命令片段。\n'
                '这会替换当前本地全部数据（现有 ${current?.hosts.length ?? 0} 台主机、${current?.keys.length ?? 0} 个私钥），且无法撤销。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const LText('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const LText('确认导入'),
                ),
              ],
            ),
          ) ??
          false;
      if (!confirmed || !mounted) return;
      await ref.read(vaultControllerProvider.notifier).replace(vault);
      _message('已导入 ${vault.hosts.length} 台主机');
    } catch (error) {
      _message('导入失败：$error');
    }
  }

  Future<void> _export() async {
    try {
      final vault = await ref.read(vaultControllerProvider.notifier).ready();
      final result = await VaultExportService().export(vault);
      if (result == VaultExportResult.saved) _message('导出完成');
    } catch (error) {
      _message('导出失败：$error');
    }
  }

  Widget _compactnessPicker({
    required String label,
    required String value,
    required ValueChanged<String> onChanged,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LText(label),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'compact',
                  label: LText('紧凑'),
                ),
                ButtonSegment(
                  value: 'normal',
                  label: LText('标准'),
                ),
                ButtonSegment(
                  value: 'comfortable',
                  label: LText('宽松'),
                ),
              ],
              selected: {value},
              onSelectionChanged: (selection) => onChanged(selection.first),
            ),
          ),
        ],
      );

  void _message(String value) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: LText(value)));
    }
  }
}
