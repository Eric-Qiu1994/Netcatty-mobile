import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/models/host.dart';
import '../../infrastructure/remote_desktop/vnc_client.dart';
import '../localization/localized_widgets.dart';

class VncViewerScreen extends StatefulWidget {
  const VncViewerScreen({super.key, required this.host});
  final HostProfile host;

  @override
  State<VncViewerScreen> createState() => _VncViewerScreenState();
}

class _VncViewerScreenState extends State<VncViewerScreen> {
  VncClient? _client;
  ui.Image? _frame;
  bool _connecting = true;
  Object? _error;
  final _textController = TextEditingController();
  final _imageKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    _client?.close();
    _frame?.dispose();
    _textController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final previous = _client;
    _client = null;
    if (previous != null) unawaited(previous.close());
    setState(() {
      _connecting = true;
      _error = null;
    });
    late final VncClient client;
    client = VncClient(
      host: widget.host.hostname,
      port: widget.host.port,
      password: widget.host.password,
      onFrame: (image) {
        if (!mounted || !identical(_client, client)) {
          image.dispose();
          return;
        }
        final prev = _frame;
        setState(() => _frame = image);
        if (prev != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => prev.dispose());
        }
      },
      onDisconnected: (err) {
        if (!mounted || !identical(_client, client)) return;
        setState(() => _error = err ?? 'VNC 连接已断开');
      },
    );
    _client = client;
    try {
      await client.connect();
      if (mounted && identical(_client, client)) {
        setState(() => _connecting = false);
      }
    } on Object catch (error) {
      if (mounted && identical(_client, client)) {
        setState(() {
          _connecting = false;
          _error = error;
        });
      }
    }
  }

  void _sendText() {
    final text = _textController.text;
    final client = _client;
    if (text.isEmpty || client == null) return;
    for (final rune in text.runes) {
      client.sendKeyEvent(rune, down: true);
      client.sendKeyEvent(rune, down: false);
    }
    _textController.clear();
  }

  void _sendCtrlAltDel() {
    final client = _client;
    if (client == null) return;
    const ctrlL = 0xffe3;
    const altL = 0xffe9;
    const del = 0xffff;
    client.sendKeyEvent(ctrlL, down: true);
    client.sendKeyEvent(altL, down: true);
    client.sendKeyEvent(del, down: true);
    client.sendKeyEvent(del, down: false);
    client.sendKeyEvent(altL, down: false);
    client.sendKeyEvent(ctrlL, down: false);
  }

  Future<void> _openExternal() async {
    final uri = Uri.parse('vnc://${widget.host.hostname}:${widget.host.port}');
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: LText('未找到支持 vnc:// 协议的外部客户端')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final frame = _frame;
    return Scaffold(
      appBar: AppBar(
        title: LText(widget.host.label),
        actions: [
          IconButton(
            tooltip: localized('刷新画面'),
            onPressed: () =>
                _client?.requestFramebufferUpdate(incremental: false),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: localized('发送 Ctrl+Alt+Del'),
            onPressed: _sendCtrlAltDel,
            icon: const Icon(Icons.keyboard_command_key),
          ),
          IconButton(
            tooltip: localized('使用外部客户端打开'),
            onPressed: _openExternal,
            icon: const Icon(Icons.open_in_new),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _connecting
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.error_outline, size: 40),
                              const SizedBox(height: 12),
                              LText('$_error', textAlign: TextAlign.center),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 10,
                                children: [
                                  FilledButton.icon(
                                    onPressed: _connect,
                                    icon: const Icon(Icons.refresh),
                                    label: const LText('重试'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _openExternal,
                                    icon: const Icon(Icons.open_in_new),
                                    label: const LText('外部客户端'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      )
                    : frame == null
                        ? const Center(child: CircularProgressIndicator())
                        : InteractiveViewer(
                            maxScale: 5,
                            minScale: 0.5,
                            child: Center(
                              child: GestureDetector(
                                onTapDown: (details) {
                                  final box = _imageKey.currentContext
                                      ?.findRenderObject() as RenderBox?;
                                  if (box == null ||
                                      box.size.width <= 0 ||
                                      box.size.height <= 0) {
                                    return;
                                  }
                                  final client = _client;
                                  if (client == null ||
                                      client.width <= 0 ||
                                      client.height <= 0) {
                                    return;
                                  }
                                  final fitted = applyBoxFit(
                                    BoxFit.contain,
                                    Size(
                                      client.width.toDouble(),
                                      client.height.toDouble(),
                                    ),
                                    box.size,
                                  );
                                  final dxOffset =
                                      (box.size.width - fitted.destination.width) /
                                          2;
                                  final dyOffset =
                                      (box.size.height - fitted.destination.height) /
                                          2;
                                  final localX =
                                      details.localPosition.dx - dxOffset;
                                  final localY =
                                      details.localPosition.dy - dyOffset;
                                  if (localX < 0 ||
                                      localY < 0 ||
                                      localX > fitted.destination.width ||
                                      localY > fitted.destination.height) {
                                    return;
                                  }
                                  final rx = (localX /
                                          fitted.destination.width *
                                          client.width)
                                      .round();
                                  final ry = (localY /
                                          fitted.destination.height *
                                          client.height)
                                      .round();
                                  client.sendPointerEvent(1, rx, ry);
                                  client.sendPointerEvent(0, rx, ry);
                                },
                                child: RawImage(
                                  key: _imageKey,
                                  image: frame,
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                          ),
          ),
          if (!_connecting && _error == null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _textController,
                        onSubmitted: (_) => _sendText(),
                        decoration: LInputDecoration(
                          hintText: '输入要发送到远程桌面的文本…',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _sendText,
                      child: const LText('发送'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
