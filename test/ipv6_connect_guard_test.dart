import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';

void main() {
  test('normalizeConnectHost strips brackets from IPv6 literals', () {
    expect(normalizeConnectHost(' [2001:db8::1] '), '2001:db8::1');
    expect(normalizeConnectHost('2001:db8::1'), '2001:db8::1');
    expect(normalizeConnectHost('example.com'), 'example.com');
  });

  test('pure IPv4 refuses IPv6 literal without invoking Socket.connect',
      () async {
    var connectCalled = false;
    await expectLater(
      connectTcpSocket(
        '[2001:db8::1]',
        22,
        timeout: const Duration(seconds: 5),
        hasIpv6Connectivity: () async => false,
        socketConnect: (host, port, {timeout}) async {
          connectCalled = true;
          throw StateError('Should not connect');
        },
      ),
      throwsA(
        isA<SocketException>().having(
          (e) => e.message,
          'message',
          contains('纯 IPv4 环境'),
        ),
      ),
    );
    expect(connectCalled, isFalse);
  });

  test('pure IPv4 skips IPv6 lookup and uses IPv4 for dual-stack domain',
      () async {
    final lookedUpTypes = <InternetAddressType>[];
    Object? connectedHost;
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);

    final socket = await connectTcpSocket(
      'dual.example.com',
      server.port,
      timeout: const Duration(seconds: 5),
      hasIpv6Connectivity: () async => false,
      lookup: (host, {type = InternetAddressType.any}) async {
        lookedUpTypes.add(type);
        if (type == InternetAddressType.IPv4) {
          return [InternetAddress.loopbackIPv4];
        }
        return [InternetAddress.loopbackIPv6];
      },
      socketConnect: (host, port, {timeout}) {
        connectedHost = host;
        return Socket.connect(host, port, timeout: timeout);
      },
    );
    await socket.close();

    expect(lookedUpTypes, [InternetAddressType.IPv4]);
    expect(connectedHost, InternetAddress.loopbackIPv4);
  });

  test('pure IPv4 reports clear error for IPv6-only domain without connecting',
      () async {
    var connectCalled = false;
    await expectLater(
      connectTcpSocket(
        'ipv6only.example.com',
        22,
        timeout: const Duration(seconds: 5),
        hasIpv6Connectivity: () async => false,
        lookup: (host, {type = InternetAddressType.any}) async {
          if (type == InternetAddressType.IPv4) {
            throw const SocketException('No A record');
          }
          return [InternetAddress('2001:db8::1')];
        },
        socketConnect: (host, port, {timeout}) async {
          connectCalled = true;
          throw StateError('Should not connect');
        },
      ),
      throwsA(
        isA<SocketException>().having(
          (e) => e.message,
          'message',
          contains('无可用 IPv4 地址'),
        ),
      ),
    );
    expect(connectCalled, isFalse);
  });

  test('IPv6 literal connects when IPv6 connectivity is available', () async {
    Object? connectedHost;
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);

    final socket = await connectTcpSocket(
      '2001:db8::1',
      server.port,
      timeout: const Duration(seconds: 5),
      hasIpv6Connectivity: () async => true,
      socketConnect: (host, port, {timeout}) {
        connectedHost = host;
        return Socket.connect(InternetAddress.loopbackIPv4, port,
            timeout: timeout);
      },
    );
    await socket.close();

    expect(connectedHost, InternetAddress('2001:db8::1'));
  });
}
