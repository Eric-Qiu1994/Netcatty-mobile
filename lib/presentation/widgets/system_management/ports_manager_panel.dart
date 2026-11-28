import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';

import '../../../application/port_forward_controller.dart';
import '../../../domain/models/system_management.dart';
import '../../../infrastructure/ssh/ssh_service.dart';
import '../../../infrastructure/ssh/system_management_service.dart';
import 'management_filter_chip.dart';

enum _PortFilter { all, tcp, udp }

class PortsManagerPanel extends ConsumerStatefulWidget {
  const PortsManagerPanel({
    super.key,
    required this.session,
    required this.service,
  });

  final ActiveTerminalSession session;
  final SystemManagementService service;

  @override
  ConsumerState<PortsManagerPanel> createState() => _PortsManagerPanelState();
}

class _PortsManagerPanelState extends ConsumerState<PortsManagerPanel> {
  final _search = TextEditingController();
  _PortFilter _filter = _PortFilter.all;
  List<RemoteListeningPort> _ports = const [];
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.service.listListeningPorts(widget.session);
      if (!mounted) return;
      setState(() {
        _ports = result;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _toggleForward(
    RemoteListeningPort item,
    ActivePortForward? existing,
  ) async {
    final controller = ref.read(portForwardControllerProvider.notifier);
    if (existing != null) {
      await controller.stop(existing.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: LText('已停止端口转发 ${existing.localPort}')),
      );
      return;
    }

    final portInput = TextEditingController(text: '${item.port}');
    final chosenPort = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const LText('一键本地端口转发'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LText(
              '将远端 ${item.forwardTargetHost}:${item.port} 转发到本机 127.0.0.1',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: portInput,
              keyboardType: TextInputType.number,
              decoration: LInputDecoration(labelText: '本地端口（0 为自动）'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, int.tryParse(portInput.text) ?? 0),
            child: const LText('启动转发'),
          ),
        ],
      ),
    );
    portInput.dispose();
    if (chosenPort == null || !mounted) return;

    try {
      await controller.startLocal(
        session: widget.session,
        localPort: chosenPort,
        remoteHost: item.forwardTargetHost,
        remotePort: item.port,
      );
      if (!mounted) return;
      final latest = ref.read(portForwardControllerProvider).lastOrNull;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: LText(
            '已启动转发：127.0.0.1:${latest?.localPort ?? chosenPort} → ${item.forwardTargetHost}:${item.port}',
          ),
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: LText('启动转发失败：$error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final forwards = ref.watch(portForwardControllerProvider);
    final query = _search.text.trim().toLowerCase();
    final filtered = _ports.where((item) {
      if (_filter == _PortFilter.tcp && !item.isTcp) return false;
      if (_filter == _PortFilter.udp && item.isTcp) return false;
      if (query.isEmpty) return true;
      return '${item.port}'.contains(query) ||
          item.address.toLowerCase().contains(query) ||
          item.processName.toLowerCase().contains(query) ||
          item.protocol.toLowerCase().contains(query);
    }).toList(growable: false);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: LInputDecoration(
                    hintText: '搜索端口、地址或进程…',
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () => setState(() => _search.clear()),
                            icon: const Icon(Icons.clear),
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: localized('刷新'),
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              ManagementFilterChip(
                label: '全部 (${_ports.length})',
                selected: _filter == _PortFilter.all,
                onSelected: () => setState(() => _filter = _PortFilter.all),
              ),
              const SizedBox(width: 8),
              ManagementFilterChip(
                label: 'TCP (${_ports.where((e) => e.isTcp).length})',
                selected: _filter == _PortFilter.tcp,
                onSelected: () => setState(() => _filter = _PortFilter.tcp),
              ),
              const SizedBox(width: 8),
              ManagementFilterChip(
                label: 'UDP (${_ports.where((e) => !e.isTcp).length})',
                selected: _filter == _PortFilter.udp,
                onSelected: () => setState(() => _filter = _PortFilter.udp),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            LText('$_error', textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh),
                              label: const LText('重试'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : filtered.isEmpty
                      ? const Center(child: LText('没有匹配的监听端口'))
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, index) {
                              final item = filtered[index];
                              final existing = item.isTcp
                                  ? forwards
                                      .cast<ActivePortForward?>()
                                      .firstWhere(
                                        (f) =>
                                            f?.kind == ForwardKind.local &&
                                            f?.remoteHost ==
                                                item.forwardTargetHost &&
                                            f?.remotePort == item.port,
                                        orElse: () => null,
                                      )
                                  : null;
                              return Card(
                                margin: EdgeInsets.zero,
                                child: ListTile(
                                  leading: CircleAvatar(
                                    child: Text(
                                      item.protocol.toUpperCase(),
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  title: Text('${item.address}:${item.port}'),
                                  subtitle: LText(
                                    item.processName.isEmpty
                                        ? (item.pid == null
                                            ? '未知进程'
                                            : 'PID ${item.pid}')
                                        : (item.pid == null
                                            ? item.processName
                                            : '${item.processName} · PID ${item.pid}'),
                                  ),
                                  trailing: item.isTcp
                                      ? FilledButton.tonal(
                                          onPressed: () =>
                                              _toggleForward(item, existing),
                                          child: LText(
                                            existing == null
                                                ? '一键转发'
                                                : '停止 (${existing.localPort})',
                                          ),
                                        )
                                      : null,
                                ),
                              );
                            },
                          ),
                        ),
        ),
      ],
    );
  }
}
