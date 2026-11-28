import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/ssh/system_management_service.dart';

void main() {
  test('parseListeningPorts parses ss -tulnp output including IPv6', () {
    const sample = '''
Netid State  Recv-Q Send-Q Local Address:Port  Peer Address:PortProcess
tcp   LISTEN 0      128        0.0.0.0:22         0.0.0.0:*    users:(("sshd",pid=912,fd=3))
tcp   LISTEN 0      511           [::]:443           [::]:*    users:(("caddy",pid=1401,fd=8))
udp   UNCONN 0      0        127.0.0.1:5353       0.0.0.0:*    users:(("avahi",pid=400,fd=12))
''';
    final ports = parseListeningPorts(sample);
    expect(ports, hasLength(3));
    expect(ports[0].protocol, 'tcp');
    expect(ports[0].address, '0.0.0.0');
    expect(ports[0].port, 22);
    expect(ports[0].processName, 'sshd');
    expect(ports[0].pid, 912);
    expect(ports[0].forwardTargetHost, '127.0.0.1');

    expect(ports[1].protocol, 'tcp');
    expect(ports[1].address, '::');
    expect(ports[1].port, 443);
    expect(ports[1].processName, 'caddy');
    expect(ports[1].forwardTargetHost, '127.0.0.1');

    expect(ports[2].protocol, 'udp');
    expect(ports[2].port, 5353);
    expect(ports[2].isTcp, isFalse);
  });

  test('parseListeningPorts parses netstat -tulnp fallback output', () {
    const sample = '''
Active Internet connections (only servers)
Proto Recv-Q Send-Q Local Address           Foreign Address         State       PID/Program name
tcp        0      0 127.0.0.1:6379          0.0.0.0:*               LISTEN      2048/redis-server
''';
    final ports = parseListeningPorts(sample);
    expect(ports, hasLength(1));
    expect(ports.single.port, 6379);
    expect(ports.single.address, '127.0.0.1');
    expect(ports.single.processName, 'redis-server');
    expect(ports.single.pid, 2048);
  });
}
