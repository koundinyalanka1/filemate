import 'package:bonsoir/bonsoir.dart';
import 'package:filemate/discovery.dart';
import 'package:flutter_test/flutter_test.dart';

BonsoirService record({
  int port = 8080,
  List<String> addresses = const ['192.168.0.11'],
  String name = 'Studio',
  String? hostname,
  Map<String, String> attributes = const {},
}) => BonsoirService.ignoreNorms(
  name: name,
  port: port,
  type: ServiceKind.dav.type,
  hostAddresses: addresses,
  hostname: hostname,
  attributes: attributes,
);

void main() {
  test('a DNS-SD name resolves, changes, disappears and can return', () {
    final index = HostIndex();
    const kind = ServiceKind.dav;
    final found = BonsoirDiscoveryServiceFoundEvent(
      service: record(addresses: [], port: 0),
    );
    final resolved = BonsoirDiscoveryServiceResolvedEvent(service: record());
    final changed = BonsoirDiscoveryServiceUpdatedEvent(
      service: record(port: 9012),
    );
    expect(index.accept(kind, found), isFalse);
    expect(index.hosts, isEmpty);
    expect(index.accept(kind, resolved), isTrue);
    expect(index.hosts.single.uri.toString(), 'http://192.168.0.11:8080/');
    expect(index.accept(kind, resolved), isFalse);
    expect(index.accept(kind, changed), isTrue);
    expect(index.hosts.single.uri.port, 9012);
    expect(
      index.accept(
        kind,
        BonsoirDiscoveryServiceLostEvent(service: found.service),
      ),
      isTrue,
    );
    expect(index.accept(kind, resolved), isFalse);
    expect(index.hosts, isEmpty);
    index.accept(kind, found);
    expect(index.accept(kind, resolved), isTrue);
    index.accept(
      ServiceKind.smb,
      BonsoirDiscoveryServiceFoundEvent(service: record(port: 445)),
    );
    expect(index.hosts.map((h) => h.kind), [kind, ServiceKind.smb]);
    expect(index.hosts.last.uri.toString(), 'smb://192.168.0.11/');
  });

  test('WebDAV paths and local TLS names are preserved without trusting other origins', () {
    final secure = resolveHost(
      ServiceKind.davs,
      record(
        hostname: 'Photo-NAS.local.',
        attributes: {'path': '/Family%20photos/'},
      ),
    );
    expect(
      secure!.uri.toString(),
      'https://photo-nas.local:8080/Family%20photos/',
    );
    expect(
      resolveHost(
        ServiceKind.davs,
        record(hostname: 'elsewhere.example.'),
      )!.uri.host,
      '192.168.0.11',
    );
    for (final path in [
      '//outside/',
      'http://outside/',
      '/%2e%2E/',
      '/./a',
      '/hello?x=1',
      '/hello#nested',
      '/bad%2Fpath',
      '/bad%5cpath',
      '/%00',
      '/%x',
    ]) {
      expect(
        resolveHost(ServiceKind.dav, record(attributes: {'path': path})),
        isNull,
        reason: path,
      );
    }
  });

  test('only supported private endpoints and safe service names are shown', () {
    for (final ip in [
      'not-an-ip',
      '127.0.0.1',
      '203.0.113.1',
      '172.32.0.1',
      '::1',
      '0.0.0.0',
    ]) {
      expect(
        resolveHost(ServiceKind.filemate, record(addresses: [ip])),
        isNull,
      );
    }
    expect(resolveHost(ServiceKind.smb, record()), isNull);
    for (final name in [' ', 'Studio\nB', 'disk\u202ehidden']) {
      expect(resolveHost(ServiceKind.filemate, record(name: name)), isNull);
    }
    expect(resolveHost(ServiceKind.filemate, record(port: 65536)), isNull);
    expect(
      resolveHost(
        ServiceKind.filemate,
        record(attributes: {'ip': '10.0.0.2'}),
      )!.address,
      '192.168.0.11',
    );
    expect(
      resolveHost(
        ServiceKind.filemate,
        record(
          addresses: ['::1', '192.168.0.11', '10.0.0.2'],
          attributes: {'ip': '10.0.0.2'},
        ),
      )!.address,
      '10.0.0.2',
    );
  });

  test('only the Filemate endpoint and protocol version are advertised', () {
    final service = announcementFor(
      Uri.parse('http://10.0.0.4:5050/a-private-capability/'),
    );
    expect(service.name, isNot(contains('private')));
    expect(service.port, 5050);
    expect(service.type, '_filemate._tcp');
    expect(service.attributes, {'ip': '10.0.0.4', 'v': '1'});
    expect(service.hostAddresses, isEmpty);
  });
}
