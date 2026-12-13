import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';

import 'nearby.dart';

enum ServiceKind {
  filemate('_filemate._tcp', 'Filemate'),
  davs('_webdavs._tcp', 'WebDAV · TLS'),
  dav('_webdav._tcp', 'WebDAV'),
  smb('_smb._tcp', 'SMB');

  final String type, label;
  const ServiceKind(this.type, this.label);
}

typedef NearbyHost = ({
  ServiceKind kind,
  String name,
  String address,
  Uri uri,
  String? pin,
});

/// Only consume advertised DNS-SD records. A TXT field can supply a folder
/// path, never a different server, scheme, port, credential or query.
NearbyHost? resolveHost(ServiceKind kind, BonsoirService service) {
  final name = service.name.trim();
  if (name.isEmpty ||
      name.length > 128 ||
      RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(name) ||
      service.port < 1 ||
      service.port > 65535) {
    return null;
  }
  final addresses = service.hostAddresses
      .map(InternetAddress.tryParse)
      .nonNulls
      .where(privateAddress)
      .map((a) => a.address)
      .toSet();
  if (addresses.isEmpty) return null;
  final preferred = service.attributes['ip'];
  final address = kind == ServiceKind.filemate && addresses.contains(preferred)
      ? preferred!
      : addresses.first;
  if (kind == ServiceKind.smb && service.port != 445) return null;
  final secure = kind == ServiceKind.davs;
  final hostname = service.hostname?.toLowerCase().replaceFirst(
    RegExp(r'\.$'),
    '',
  );
  final localName =
      hostname != null &&
      RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.local$')
          .hasMatch(hostname);
  final rawPath = (kind == ServiceKind.dav || secure)
      ? service.attributes['path'] ?? '/'
      : '/';
  if (!rawPath.startsWith('/') ||
      rawPath.startsWith('//') ||
      rawPath.length > 1024 ||
      rawPath.contains(RegExp(r'[?#]'))) {
    return null;
  }
  try {
    final segments = rawPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.decodeComponent)
        .toList();
    if (segments.any(
      (s) => s == '.' || s == '..' || RegExp(r'[/\\\x00-\x1f]').hasMatch(s),
    )) {
      return null;
    }
    final uri = Uri(
      scheme: secure
          ? 'https'
          : kind == ServiceKind.smb
          ? 'smb'
          : 'http',
      host: secure && localName ? hostname : address,
      port: kind == ServiceKind.smb ? null : service.port,
      pathSegments: ['', ...segments, ''],
    );
    final pin = service.attributes['key'];
    if (kind == ServiceKind.filemate &&
        pin != null &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(pin)) {
      return (
        kind: kind,
        name: name,
        address: address,
        uri: Uri(scheme: 'https', host: address, port: service.port, path: '/'),
        pin: pin,
      );
    }
    return (kind: kind, name: name, address: address, uri: uri, pin: null);
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// A lost service may still have an outstanding asynchronous resolution.
/// Ignore late results until the service is found again.
class HostIndex {
  final _known = <(ServiceKind, String), NearbyHost>{};
  final _lost = <(ServiceKind, String)>{};

  List<NearbyHost> get hosts => _known.values.toList()
    ..sort((a, b) {
      final order = a.kind.index.compareTo(b.kind.index);
      return order != 0
          ? order
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

  bool accept(ServiceKind kind, BonsoirDiscoveryEvent event) {
    final service = event.service;
    if (service == null) return false;
    final key = (kind, service.name.toLowerCase());
    if (event is BonsoirDiscoveryServiceLostEvent) {
      _lost.add(key);
      return _known.remove(key) != null;
    }
    if (event is BonsoirDiscoveryServiceFoundEvent) _lost.remove(key);
    if (_lost.contains(key)) return false;
    final host = resolveHost(kind, service);
    if (host == null || _known[key] == host) return false;
    _known[key] = host;
    return true;
  }
}

class _Watch {
  final BonsoirDiscovery browser;
  StreamSubscription<BonsoirDiscoveryEvent>? events;
  _Watch(ServiceKind kind)
    : browser = BonsoirDiscovery(type: kind.type, printLogs: false);

  Future<void> close() async {
    try {
      await events?.cancel();
      if (browser.isReady && !browser.isStopped) await browser.stop();
    } catch (_) {
      // The OS may already have closed the browser after network loss.
    }
  }
}

/// The network dialog owns discovery. Refresh creates a fresh set of
/// listeners, so an older search cannot repopulate the new list.
class WifiDiscovery extends ChangeNotifier {
  HostIndex _index = HostIndex();
  final _failed = <ServiceKind>{};
  final _watches = <_Watch>[];
  int _generation = 0;
  List<NearbyHost> get hosts => _index.hosts;
  bool get unavailable => _failed.length == ServiceKind.values.length;

  Future<void> refresh() async {
    final generation = ++_generation;
    final previous = _watches.toList();
    _watches.clear();
    _index = HostIndex();
    _failed.clear();
    notifyListeners();
    await Future.wait(previous.map((watch) => watch.close()));
    if (generation != _generation) return;
    await Future.wait(
      ServiceKind.values.map((kind) => _browse(kind, generation)),
    );
  }

  Future<void> _browse(ServiceKind kind, int generation) async {
    void fail() {
      if (generation == _generation && _failed.add(kind)) notifyListeners();
    }

    try {
      final watch = _Watch(kind);
      final browser = watch.browser;
      await browser.initialize();
      if (generation != _generation) {
        await watch.close();
        return;
      }
      _watches.add(watch);
      watch.events = browser.eventStream!.listen((event) {
        if (generation != _generation) return;
        if (event is BonsoirDiscoveryStoppedEvent) fail();
        if (_index.accept(kind, event)) notifyListeners();
        if (event is BonsoirDiscoveryServiceFoundEvent &&
            event.service.hostAddresses.isEmpty) {
          unawaited(
            event.service.resolve(browser.serviceResolver).catchError((
              Object _,
            ) {
              // A single host disappearing must not hide other services.
            }),
          );
        }
      }, onError: (Object _) => fail());
      await browser.start();
    } catch (_) {
      fail();
    }
  }

  @override
  void dispose() {
    _generation++;
    for (final watch in _watches) {
      unawaited(watch.close());
    }
    super.dispose();
  }
}

/// The advertisement contains only the public service endpoint. The code,
/// filenames and capability URL stay out of multicast traffic.
BonsoirService announcementFor(Uri url, [String? pin]) => BonsoirService(
  name: 'Filemate • ${Platform.operatingSystem} ${url.port}',
  type: ServiceKind.filemate.type,
  port: url.port,
  attributes: {'v': pin == null ? '1' : '2', 'ip': url.host, 'key': ?pin},
);

class ShareAnnouncement {
  BonsoirBroadcast? _broadcast;
  StreamSubscription<BonsoirBroadcastEvent>? _events;

  Future<String?> publish(Uri url, [String? pin]) async {
    final ready = Completer<String?>();
    void finish(String? name) {
      if (!ready.isCompleted) ready.complete(name);
    }

    try {
      final broadcast = _broadcast = BonsoirBroadcast(
        printLogs: false,
        service: announcementFor(url, pin),
      );
      await broadcast.initialize();
      if (_broadcast != broadcast) {
        await broadcast.stop();
        return null;
      }
      _events = broadcast.eventStream!.listen(
        (event) {
          if (event is BonsoirBroadcastStartedEvent) finish(event.service.name);
          if (event is BonsoirBroadcastStoppedEvent) finish(null);
        },
        onError: (Object _) => finish(null),
        onDone: () => finish(null),
      );
      await broadcast.start();
      return await ready.future;
    } catch (_) {
      return null;
    }
  }

  Future<void> stop() async {
    final broadcast = _broadcast;
    _broadcast = null;
    try {
      await _events?.cancel();
      if (broadcast != null && broadcast.isReady && !broadcast.isStopped) {
        await broadcast.stop();
      }
    } catch (_) {
      // Network changes can close a registration before the dialog closes.
    }
  }
}
