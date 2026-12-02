import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../infrastructure/ssh/ssh_service.dart';

enum ForwardKind { local, dynamic }

class ActivePortForward {
  ActivePortForward({
    required this.id,
    required this.kind,
    required this.localPort,
    this.remoteHost,
    this.remotePort,
    this.server,
    this.dynamic,
    Set<Socket>? sockets,
  }) : _sockets = sockets ?? <Socket>{};
  final String id;
  final ForwardKind kind;
  final int localPort;
  final String? remoteHost;
  final int? remotePort;
  final ServerSocket? server;
  final SSHDynamicForward? dynamic;
  final Set<Socket> _sockets;

  Future<void> close() async {
    for (final socket in _sockets.toList(growable: false)) {
      socket.destroy();
    }
    _sockets.clear();
    await server?.close();
    await dynamic?.close();
  }
}

final portForwardControllerProvider =
    StateNotifierProvider<PortForwardController, List<ActivePortForward>>(
  (ref) => PortForwardController(),
);

class PortForwardController extends StateNotifier<List<ActivePortForward>> {
  PortForwardController() : super(const []);

  Future<void> startLocal({
    required ActiveTerminalSession session,
    required int localPort,
    required String remoteHost,
    required int remotePort,
  }) async {
    final client = session.sshClient;
    if (client == null) throw StateError('需要活动 SSH 会话');
    final server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      localPort,
    );
    final sockets = <Socket>{};
    final id = 'local-${server.port}-$remoteHost-$remotePort';
    server.listen((socket) async {
      sockets.add(socket);
      try {
        final channel = await client.forwardLocal(remoteHost, remotePort);
        void teardown() {
          sockets.remove(socket);
          socket.destroy();
          channel.close();
        }

        unawaited(
          socket
              .cast<List<int>>()
              .pipe(channel.sink)
              .catchError((Object _) {})
              .whenComplete(teardown),
        );
        unawaited(
          channel.stream
              .cast<List<int>>()
              .pipe(socket)
              .catchError((Object _) {})
              .whenComplete(teardown),
        );
      } catch (_) {
        sockets.remove(socket);
        socket.destroy();
      }
    });
    state = [
      ...state,
      ActivePortForward(
        id: id,
        kind: ForwardKind.local,
        localPort: server.port,
        remoteHost: remoteHost,
        remotePort: remotePort,
        server: server,
        sockets: sockets,
      ),
    ];
    unawaited(session.done.then(
      (_) => _stopIfMounted(id),
      onError: (Object _, StackTrace __) => _stopIfMounted(id),
    ));
  }

  Future<void> startDynamic({
    required ActiveTerminalSession session,
    required int localPort,
  }) async {
    final client = session.sshClient;
    if (client == null) throw StateError('需要活动 SSH 会话');
    final dynamic = await client.forwardDynamic(bindPort: localPort);
    final id = 'dynamic-${dynamic.port}';
    state = [
      ...state,
      ActivePortForward(
        id: id,
        kind: ForwardKind.dynamic,
        localPort: dynamic.port,
        dynamic: dynamic,
      ),
    ];
    unawaited(session.done.then(
      (_) => _stopIfMounted(id),
      onError: (Object _, StackTrace __) => _stopIfMounted(id),
    ));
  }

  void _stopIfMounted(String id) {
    if (!mounted) return;
    unawaited(stop(id));
  }

  Future<void> stop(String id) async {
    ActivePortForward? item;
    for (final value in state) {
      if (value.id == id) {
        item = value;
        break;
      }
    }
    if (mounted) {
      state = state.where((value) => value.id != id).toList();
    }
    await item?.close();
  }

  @override
  void dispose() {
    for (final item in state) {
      unawaited(item.close());
    }
    super.dispose();
  }
}
