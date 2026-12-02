import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../application/session_controller.dart';
import '../../application/settings_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../application/home_navigation.dart';
import '../../infrastructure/ssh/ssh_service.dart';
import '../widgets/empty_state.dart';
import '../widgets/host_editor.dart';
import '../widgets/host_system_icon.dart';
import 'vnc_viewer_screen.dart';

class VaultScreen extends ConsumerStatefulWidget {
  const VaultScreen({super.key});

  @override
  ConsumerState<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends ConsumerState<VaultScreen> {
  final _search = TextEditingController();
  String? _group;
  bool _hostDialogOpen = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(vaultControllerProvider);
    final connectedHostIds = ref.watch(
      sessionControllerProvider.select(
        (value) => value.sessions
            .where((s) => s.connected)
            .map((s) => s.host.id)
            .toSet(),
      ),
    );
    final settings = ref.watch(settingsControllerProvider);
    final viewMode = settings.serverViewMode;
    final vault = state.data;
    final groups = vault?.customGroups ?? const <String>[];
    final selectedGroup = groups.contains(_group) ? _group : null;
    if (_group != null && selectedGroup == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _group != null && !groups.contains(_group)) {
          setState(() => _group = null);
        }
      });
    }
    final hosts = (vault?.hosts ?? const <HostProfile>[]).where((host) {
      final query = _search.text.toLowerCase();
      final matchesQuery = query.isEmpty ||
          host.label.toLowerCase().contains(query) ||
          host.hostname.toLowerCase().contains(query) ||
          host.tags.any((tag) => tag.toLowerCase().contains(query));
      return matchesQuery &&
          (selectedGroup == null || host.group == selectedGroup);
    }).toList()
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      });

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
            child: Row(
              children: [
                Icon(Icons.pets, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 10),
                LText(
                  'Netcatty',
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                PopupMenuButton<String>(
                  tooltip: localized('服务器视图'),
                  initialValue: viewMode,
                  onSelected: (value) => ref
                      .read(settingsControllerProvider.notifier)
                      .update(settings.copyWith(serverViewMode: value)),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'grid',
                      child: ListTile(
                        leading: Icon(Icons.grid_view_outlined),
                        title: LText('网格视图'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'compactGrid',
                      child: ListTile(
                        leading: Icon(Icons.apps_outlined),
                        title: LText('网格小图'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'list',
                      child: ListTile(
                        leading: Icon(Icons.view_list_outlined),
                        title: LText('列表视图'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'tree',
                      child: ListTile(
                        leading: Icon(Icons.account_tree_outlined),
                        title: LText('树形视图'),
                      ),
                    ),
                  ],
                  icon: Icon(switch (viewMode) {
                    'compactGrid' => Icons.apps_outlined,
                    'list' => Icons.view_list_outlined,
                    'tree' => Icons.account_tree_outlined,
                    _ => Icons.grid_view_outlined,
                  }),
                ),
                IconButton(
                  tooltip: localized('添加主机'),
                  onPressed: () => _editHost(),
                  icon: const Icon(Icons.add_circle_outline),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: LInputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: '搜索主机、地址或标签',
                isDense: true,
                suffixIcon: _search.text.isNotEmpty
                    ? IconButton(
                        tooltip: localized('清除'),
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _search.clear();
                          setState(() {});
                        },
                      )
                    : null,
              ),
            ),
          ),
          if (groups.isNotEmpty)
            SizedBox(
              height: 48,
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                scrollDirection: Axis.horizontal,
                children: [
                  _VaultGroupChip(
                    key: const ValueKey('vault-group-chip-all'),
                    label: '全部',
                    selected: selectedGroup == null,
                    onSelected: () => setState(() => _group = null),
                  ),
                  const SizedBox(width: 8),
                  for (final group in groups) ...[
                    _VaultGroupChip(
                      key: ValueKey('vault-group-chip-$group'),
                      label: group,
                      selected: selectedGroup == group,
                      onSelected: () => setState(() => _group = group),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
          Expanded(
            child: state.loading && vault == null
                ? const Center(child: CircularProgressIndicator())
                : hosts.isEmpty
                    ? EmptyState(
                        icon: Icons.dns_outlined,
                        title: '还没有服务器',
                        subtitle: '添加 SSH 或 Telnet 连接，云同步后也会出现在这里。',
                        action: FilledButton.icon(
                          onPressed: () => _editHost(),
                          icon: const Icon(Icons.add),
                          label: const LText('添加主机'),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () =>
                            ref.read(vaultControllerProvider.notifier).load(),
                        child: switch (viewMode) {
                          'grid' => GridView.builder(
                              padding: const EdgeInsets.all(12),
                              gridDelegate:
                                  const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 230,
                                mainAxisExtent: 148,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                              ),
                              itemCount: hosts.length,
                              itemBuilder: (_, index) => _HostCard(
                                host: hosts[index],
                                connected:
                                    connectedHostIds.contains(hosts[index].id),
                                onConnect: () => _showHostDetails(hosts[index]),
                                onEdit: () => _editHost(hosts[index]),
                              ),
                            ),
                          'compactGrid' => GridView.builder(
                              padding: const EdgeInsets.all(10),
                              gridDelegate:
                                  const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 145,
                                mainAxisExtent: 108,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                              ),
                              itemCount: hosts.length,
                              itemBuilder: (_, index) => _CompactHostCard(
                                host: hosts[index],
                                connected:
                                    connectedHostIds.contains(hosts[index].id),
                                onConnect: () => _showHostDetails(hosts[index]),
                                onEdit: () => _editHost(hosts[index]),
                              ),
                            ),
                          'tree' => _HostTree(
                              hosts: hosts,
                              connectedHostIds: connectedHostIds,
                              onConnect: _showHostDetails,
                              onEdit: _editHost,
                            ),
                          _ => ListView.separated(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              itemCount: hosts.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 4),
                              itemBuilder: (_, index) => _HostTile(
                                host: hosts[index],
                                connected:
                                    connectedHostIds.contains(hosts[index].id),
                                onConnect: () => _showHostDetails(hosts[index]),
                                onEdit: () => _editHost(hosts[index]),
                              ),
                            ),
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Future<void> _connect(HostProfile host) async {
    if (host.protocol == HostProtocol.vnc) {
      final vault = await ref.read(vaultControllerProvider.notifier).ready();
      final resolved = resolveHostWithGroupDefaults(host, vault.extras);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => VncViewerScreen(host: resolved),
        ),
      );
      return;
    }
    if (host.protocol == HostProtocol.rdp) {
      final vault = await ref.read(vaultControllerProvider.notifier).ready();
      final resolved = resolveHostWithGroupDefaults(host, vault.extras);
      if (!mounted) return;
      await _connectRdp(resolved);
      return;
    }
    ref.read(homeTabProvider.notifier).state = 1;
    try {
      await ref.read(sessionControllerProvider.notifier).connect(
            host,
            _verifyHostKey,
            keyboardInteractive: _promptKeyboardInteractive,
            onPassphraseRequest: _promptKeyPassphrase,
          );
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: LText('${host.label} 已连接')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: LText('连接失败：$error')));
      }
    }
  }

  Future<void> _connectRdp(HostProfile host) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
          content: LText('正在检测 RDP 端口连通性 (${host.hostname}:${host.port})…')),
    );
    try {
      final vault = await ref.read(vaultControllerProvider.notifier).ready();
      await ref.read(sshServiceProvider).testConnection(
            host,
            vault.proxyProfiles,
          );
    } on Object catch (error) {
      if (!mounted) return;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(content: LText('RDP 端口不可达：$error')),
      );
      return;
    }
    if (!mounted) return;
    messenger.hideCurrentSnackBar();

    final address = '${host.hostname}:${host.port}';
    final userPart = host.username.isNotEmpty
        ? '&username=s:${Uri.encodeComponent(host.username)}'
        : '';
    for (final scheme in const ['rdp', 'ms-rd']) {
      final uri = Uri.parse(
        '$scheme://full%20address=s:${Uri.encodeComponent(address)}$userPart',
      );
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.desktop_windows_outlined),
        title: LText('RDP 连接 · ${host.label}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const LText(
              '目标端口连通正常，但未检测到支持 rdp:// 的外部客户端。可导出 .rdp 文件并用 Windows App / FreeRDP 打开，或复制信息手动连接：',
            ),
            const SizedBox(height: 12),
            LSelectableText('地址：$address'),
            if (host.username.isNotEmpty)
              LSelectableText('用户名：${host.username}'),
            if (host.password?.isNotEmpty == true) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Expanded(child: LText('密码：••••••••')),
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: host.password!));
                      messenger.showSnackBar(
                        const SnackBar(content: LText('已复制 RDP 密码')),
                      );
                    },
                    icon: const Icon(Icons.copy, size: 16),
                    label: const LText('复制密码'),
                  ),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: address));
              Navigator.pop(context);
              messenger.showSnackBar(
                const SnackBar(content: LText('已复制 RDP 地址')),
              );
            },
            child: const LText('复制地址'),
          ),
          FilledButton.icon(
            onPressed: () async {
              Navigator.pop(context);
              await _shareRdpFile(host);
            },
            icon: const Icon(Icons.open_in_new),
            label: const LText('用其他应用打开 .rdp'),
          ),
        ],
      ),
    );
  }

  Future<void> _shareRdpFile(HostProfile host) async {
    final content = buildRdpFileContent(host);
    final dir = await getTemporaryDirectory();
    final safeName = host.label.replaceAll(RegExp(r'[^\w\-.]+'), '_');
    final file = File('${dir.path}/$safeName.rdp');
    await file.writeAsString(content);
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path, mimeType: 'application/x-rdp')]),
    );
  }

  Future<({String passphrase, bool save})?> _promptKeyPassphrase(
    SshKeyProfile key,
  ) async {
    if (!mounted) return null;
    final controller = TextEditingController();
    var saveToKeychain = true;
    var obscure = true;
    final result = await showDialog<({String passphrase, bool save})>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          icon: const Icon(Icons.vpn_key_outlined),
          title: const LText('输入私钥口令'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LText('私钥「${key.label}」已加密，请输入口令：'),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                obscureText: obscure,
                autofocus: true,
                onSubmitted: (_) => Navigator.pop(
                  context,
                  (passphrase: controller.text, save: saveToKeychain),
                ),
                decoration: LInputDecoration(
                  labelText: '私钥口令',
                  suffixIcon: IconButton(
                    onPressed: () => setDialogState(() => obscure = !obscure),
                    icon: Icon(
                      obscure ? Icons.visibility : Icons.visibility_off,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: saveToKeychain,
                onChanged: (v) =>
                    setDialogState(() => saveToKeychain = v ?? true),
                title: const LText('保存到钥匙串'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const LText('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                (passphrase: controller.text, save: saveToKeychain),
              ),
              child: const LText('确认'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _showHostDetails(HostProfile host) async {
    if (_hostDialogOpen) return;
    _hostDialogOpen = true;
    try {
      await _showHostDetailsInner(host);
    } finally {
      _hostDialogOpen = false;
    }
  }

  Future<void> _showHostDetailsInner(HostProfile host) async {
    final vault = await ref.read(vaultControllerProvider.notifier).ready();
    host = vault.hosts.firstWhere(
      (value) => value.id == host.id,
      orElse: () => host,
    );
    if (!mounted) return;
    final key = vault.keys.cast<SshKeyProfile?>().firstWhere(
          (value) => value?.id == host.identityFileId,
          orElse: () => null,
        );
    final jumps = host.hostChainIds
        .map((id) => vault.hosts.cast<HostProfile?>().firstWhere(
              (value) => value?.id == id,
              orElse: () => null,
            ))
        .whereType<HostProfile>()
        .toList();
    final profile = vault.proxyProfiles.cast<ProxyProfile?>().firstWhere(
          (value) => value?.id == host.proxyProfileId,
          orElse: () => null,
        );
    final proxy = profile?.config ?? host.proxyConfig;
    final action = await showDialog<_HostAction>(
      context: context,
      builder: (context) => AlertDialog(
        icon: HostSystemIcon(host: host, size: 52),
        title: LText(host.label),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DetailRow(
                icon: Icons.link,
                label: '连接地址',
                value:
                    '${host.protocol.name.toUpperCase()}  ${host.username}@${host.hostname}:${host.port}',
              ),
              if (host.systemInfo != null)
                _DetailRow(
                  icon: Icons.memory_outlined,
                  label: '系统',
                  value: [
                    host.systemInfo!.prettyName,
                    if (host.systemInfo!.kernel.isNotEmpty)
                      host.systemInfo!.kernel,
                    if (host.systemInfo!.cores > 0)
                      '${host.systemInfo!.cores} 核',
                  ].join(' · '),
                ),
              _DetailRow(
                icon: Icons.key_outlined,
                label: '认证',
                value: key == null
                    ? (host.password?.isNotEmpty == true ? '密码' : '自动 / 交互式')
                    : '私钥 · ${key.label}',
              ),
              if (jumps.isNotEmpty)
                _DetailRow(
                  icon: Icons.alt_route,
                  label: '跳板机',
                  value: jumps.map((value) => value.label).join(' → '),
                ),
              if (proxy != null)
                _DetailRow(
                  icon: Icons.public,
                  label: '代理',
                  value:
                      '${proxy.type.name.toUpperCase()} · ${proxy.host}:${proxy.port}',
                ),
              if (host.group?.isNotEmpty == true)
                _DetailRow(
                  icon: Icons.folder_outlined,
                  label: '分组',
                  value: host.group!,
                ),
              if (host.tags.isNotEmpty)
                _DetailRow(
                  icon: Icons.sell_outlined,
                  label: '标签',
                  value: host.tags.join('、'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(context, _HostAction.test),
            icon: const Icon(Icons.network_check_outlined),
            label: const LText('测试连接'),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, _HostAction.edit),
            icon: const Icon(Icons.edit_outlined),
            label: const LText('编辑'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, _HostAction.connect),
            icon: const Icon(Icons.terminal),
            label: const LText('连接'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == _HostAction.test) {
      await _testConnection(host, vault.proxyProfiles);
    } else if (action == _HostAction.edit) {
      await _editHost(host);
    } else if (action == _HostAction.connect) {
      await _connect(host);
    }
  }

  Future<void> _testConnection(
    HostProfile host,
    List<ProxyProfile> proxyProfiles,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(content: LText('正在测试连接到 ${host.label}…')),
    );
    try {
      final elapsed = await ref
          .read(sshServiceProvider)
          .testConnection(host, proxyProfiles);
      if (!mounted) return;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: LText(
            '${host.label} 连接正常（延迟 ${elapsed.inMilliseconds} ms）',
          ),
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(content: LText('连接测试失败：$error')),
      );
    }
  }

  Future<bool> _verifyHostKey(
    HostProfile host,
    String algorithm,
    String fingerprint,
  ) async {
    final vault = ref.read(vaultControllerProvider).data;
    if (vault == null) return false;
    final entries = (vault.extras['knownHosts'] as List? ?? const [])
        .whereType<Map>()
        .map((value) => Map<String, dynamic>.from(value))
        .toList();
    final index = entries.indexWhere(
      (value) =>
          value['hostname'] == host.hostname &&
          ((value['port'] as num?)?.toInt() ?? 22) == host.port,
    );
    final existing = index < 0 ? null : entries[index];
    if (existing?['fingerprint'] == fingerprint &&
        existing?['keyType'] == algorithm) {
      return true;
    }
    if (!mounted) return false;
    final changed = existing != null;
    final accepted = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            icon: Icon(
              changed ? Icons.warning_amber : Icons.verified_user_outlined,
              color: changed ? Colors.redAccent : null,
            ),
            title: LText(changed ? '服务器指纹已变化' : '确认服务器指纹'),
            content: LSelectableText(
              '${host.hostname}:${host.port}\n$algorithm\n$fingerprint\n\n'
              '${changed ? '这可能表示服务器重装，也可能是中间人攻击。请重新向管理员核对。' : '首次连接前请与管理员核对。'}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('拒绝'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: LText(changed ? '确认更新' : '接受并记住'),
              ),
            ],
          ),
        ) ??
        false;
    if (!accepted) return false;
    if (!mounted) return true;
    final controller = ref.read(vaultControllerProvider.notifier);
    final freshVault = await controller.ready();
    final freshEntries = (freshVault.extras['knownHosts'] as List? ?? const [])
        .whereType<Map>()
        .map((value) => Map<String, dynamic>.from(value))
        .toList();
    final freshIndex = freshEntries.indexWhere(
      (value) =>
          value['hostname'] == host.hostname &&
          ((value['port'] as num?)?.toInt() ?? 22) == host.port,
    );
    final record = {
      'hostname': host.hostname,
      'port': host.port,
      'keyType': algorithm,
      'fingerprint': fingerprint,
      'acceptedAt': DateTime.now().millisecondsSinceEpoch,
    };
    if (freshIndex < 0) {
      freshEntries.add(record);
    } else {
      freshEntries[freshIndex] = record;
    }
    unawaited(
      controller.replace(
        freshVault.copyWith(
          extras: {...freshVault.extras, 'knownHosts': freshEntries},
        ),
      ),
    );
    return true;
  }

  Future<List<String>?> _promptKeyboardInteractive(
    String name,
    String instruction,
    List<({bool echo, String text})> prompts,
  ) async {
    if (!mounted) return null;
    if (prompts.isEmpty) return const [];
    final controllers = prompts.map((_) => TextEditingController()).toList();
    return showDialog<List<String>>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: LText(name.isEmpty ? '交互式认证' : name),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (instruction.isNotEmpty) ...[
                LText(instruction),
                const SizedBox(height: 12),
              ],
              for (var index = 0; index < prompts.length; index++) ...[
                TextField(
                  controller: controllers[index],
                  obscureText: !prompts[index].echo,
                  autofocus: index == 0,
                  decoration: LInputDecoration(labelText: prompts[index].text),
                ),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              context,
              controllers.map((value) => value.text).toList(),
            ),
            child: const LText('继续'),
          ),
        ],
      ),
    );
  }

  Future<void> _editHost([HostProfile? host]) async {
    if (_hostDialogOpen) return;
    _hostDialogOpen = true;
    try {
      await _editHostInner(host);
    } finally {
      _hostDialogOpen = false;
    }
  }

  Future<void> _editHostInner([HostProfile? host]) async {
    final vault = await ref.read(vaultControllerProvider.notifier).ready();
    var resolvedHost = host;
    if (host != null) {
      resolvedHost = vault.hosts.firstWhere(
        (value) => value.id == host.id,
        orElse: () => host,
      );
    }
    if (!mounted) return;
    final result = await showModalBottomSheet<HostProfile>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => HostEditor(
        host: resolvedHost,
        onDelete: resolvedHost == null
            ? null
            : () => _confirmDeleteHost(resolvedHost!),
      ),
    );
    if (result != null) {
      await ref.read(vaultControllerProvider.notifier).upsertHost(result);
    }
  }

  Future<bool> _confirmDeleteHost(HostProfile host) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            icon: const Icon(Icons.delete_outline),
            title: const LText('删除服务器？'),
            content: LText('将从保险库中删除“${host.label}”，此操作可通过云同步传播到其他设备。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LText('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return false;
    await ref.read(vaultControllerProvider.notifier).deleteHost(host.id);
    return true;
  }
}

class _VaultGroupChip extends StatelessWidget {
  const _VaultGroupChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 36,
        child: ChoiceChip(
          selected: selected,
          showCheckmark: false,
          onSelected: (_) => onSelected(),
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
          padding: EdgeInsets.zero,
          labelPadding: const EdgeInsets.symmetric(horizontal: 8),
          label: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 52, minHeight: 28),
            child: Center(
              child: LText(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      );
}

class _HostTree extends StatelessWidget {
  const _HostTree({
    required this.hosts,
    this.connectedHostIds = const {},
    required this.onConnect,
    required this.onEdit,
  });

  final List<HostProfile> hosts;
  final Set<String> connectedHostIds;
  final ValueChanged<HostProfile> onConnect;
  final ValueChanged<HostProfile> onEdit;

  @override
  Widget build(BuildContext context) {
    final grouped = <String, List<HostProfile>>{};
    for (final host in hosts) {
      grouped
          .putIfAbsent(
              host.group?.trim().isNotEmpty == true
                  ? host.group!.trim()
                  : '未分组',
              () => <HostProfile>[])
          .add(host);
    }
    final groups = grouped.keys.toList()
      ..sort((a, b) {
        if (a == '未分组') return 1;
        if (b == '未分组') return -1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: groups.length,
      itemBuilder: (context, index) {
        final group = groups[index];
        final children = grouped[group]!;
        return Card(
          margin: const EdgeInsets.only(bottom: 6),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            initiallyExpanded: true,
            dense: true,
            visualDensity: VisualDensity.compact,
            tilePadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
            leading: Icon(
              group == '未分组'
                  ? Icons.folder_off_outlined
                  : Icons.folder_outlined,
              size: 20,
              color: Theme.of(context).colorScheme.primary,
            ),
            title: LText(
              group,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            subtitle: LText(
              '${children.length} 台服务器',
              style: const TextStyle(fontSize: 11),
            ),
            children: [
              for (final host in children)
                ListTile(
                  dense: true,
                  visualDensity: const VisualDensity(vertical: -2),
                  contentPadding: const EdgeInsets.only(left: 20, right: 6),
                  onTap: () => onConnect(host),
                  leading: HostSystemIcon(host: host, size: 28),
                  title: Row(
                    children: [
                      if (connectedHostIds.contains(host.id)) ...[
                        const _ConnectedDot(),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: LText(
                          host.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                    ],
                  ),
                  subtitle: LText(
                    '${host.username}@${host.hostname}:${host.port}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: IconButton(
                    tooltip: localized('编辑'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onEdit(host),
                    icon: const Icon(Icons.more_vert, size: 18),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _HostCard extends StatelessWidget {
  const _HostCard({
    required this.host,
    this.connected = false,
    required this.onConnect,
    required this.onEdit,
  });
  final HostProfile host;
  final bool connected;
  final VoidCallback onConnect;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) => Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onConnect,
          onLongPress: onEdit,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    HostSystemIcon(host: host, size: 40),
                    const Spacer(),
                    if (connected) ...[
                      const _ConnectedDot(),
                      const SizedBox(width: 6),
                    ],
                    if (host.pinned) const Icon(Icons.push_pin, size: 16),
                    IconButton(
                      onPressed: onEdit,
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.more_horiz),
                    ),
                  ],
                ),
                const Spacer(),
                LText(
                  host.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 16),
                ),
                const SizedBox(height: 4),
                LText(
                  '${host.username}@${host.hostname}:${host.port}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (host.group?.isNotEmpty == true)
                  LText(
                    host.group!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
}

class _CompactHostCard extends StatelessWidget {
  const _CompactHostCard({
    required this.host,
    this.connected = false,
    required this.onConnect,
    required this.onEdit,
  });
  final HostProfile host;
  final bool connected;
  final VoidCallback onConnect;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onConnect,
          onLongPress: onEdit,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    HostSystemIcon(host: host, size: 28),
                    const Spacer(),
                    if (connected) ...[
                      const _ConnectedDot(),
                      const SizedBox(width: 4),
                    ],
                    if (host.pinned) const Icon(Icons.push_pin, size: 13),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: onEdit,
                      child: const Padding(
                        padding: EdgeInsets.all(2),
                        child: Icon(Icons.more_horiz, size: 16),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                LText(
                  host.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                LText(
                  host.hostname,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      );
}

class _HostTile extends StatelessWidget {
  const _HostTile({
    required this.host,
    this.connected = false,
    required this.onConnect,
    required this.onEdit,
  });
  final HostProfile host;
  final bool connected;
  final VoidCallback onConnect;
  final VoidCallback onEdit;
  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          dense: true,
          visualDensity: const VisualDensity(vertical: -2),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          onTap: onConnect,
          leading: HostSystemIcon(host: host, size: 30),
          title: Row(
            children: [
              if (connected) ...[
                const _ConnectedDot(),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: LText(
                  host.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          subtitle: LText(
            '${host.username}@${host.hostname}:${host.port}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11),
          ),
          trailing: IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onEdit,
            icon: const Icon(Icons.more_vert, size: 18),
          ),
        ),
      );
}

enum _HostAction { connect, edit, test }

class _ConnectedDot extends StatelessWidget {
  const _ConnectedDot();

  @override
  Widget build(BuildContext context) => Container(
        width: 8,
        height: 8,
        decoration: const BoxDecoration(
          color: Colors.greenAccent,
          shape: BoxShape.circle,
        ),
      );
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 19, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 12),
            SizedBox(
              width: 62,
              child: LText(
                label,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Expanded(child: LSelectableText(value)),
          ],
        ),
      );
}
