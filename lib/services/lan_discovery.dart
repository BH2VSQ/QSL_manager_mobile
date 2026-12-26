import 'dart:async';
import 'dart:convert';
import 'dart:io';

class DiscoveredServer {
  const DiscoveredServer({
    required this.name,
    required this.host,
    required this.port,
    required this.apiBaseUrl,
  });

  final String name;
  final String host;
  final int port;
  final String apiBaseUrl;

  String get endpointLabel => '$host:$port';
}

/// Discovers QSLCard-Manager services through the UDP LAN discovery responder.
/// The scanner sends both limited broadcast and common /24 directed broadcasts.
class LanDiscoveryService {
  static const int discoveryPort = 7056;
  static const String requestMessage = 'QSL_MANAGER_DISCOVER_V1';

  static Future<List<DiscoveredServer>> scan({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      0,
      reuseAddress: true,
    );
    socket.broadcastEnabled = true;
    final found = <String, DiscoveredServer>{};

    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      Datagram? datagram;
      while ((datagram = socket.receive()) != null) {
        try {
          final decoded = jsonDecode(utf8.decode(datagram!.data));
          if (decoded is! Map || decoded['service'] != 'qsl-card-manager') continue;
          final host = (decoded['host'] ?? '').toString().trim();
          final port = int.tryParse((decoded['port'] ?? '').toString());
          if (host.isEmpty || port == null || port < 1 || port > 65535) continue;
          final apiBaseUrl = (decoded['api_url'] ?? 'http://$host:$port/api').toString();
          final uri = Uri.tryParse(apiBaseUrl);
          if (uri == null || !uri.hasScheme || uri.host.isEmpty) continue;
          final server = DiscoveredServer(
            name: (decoded['name'] ?? 'QSLCard-Manager').toString(),
            host: host,
            port: port,
            apiBaseUrl: apiBaseUrl,
          );
          found[server.apiBaseUrl] = server;
        } catch (_) {
          // Ignore unrelated broadcast packets and malformed responses.
        }
      }
    });

    final request = utf8.encode(requestMessage);
    final targets = <String>{'255.255.255.255'};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: true,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          final octets = address.rawAddress;
          if (octets.length != 4 || octets[0] == 127 || octets[0] == 0 || octets[0] >= 224) continue;
          targets.add('${octets[0]}.${octets[1]}.${octets[2]}.255');
        }
      }
    } catch (_) {
      // Limited broadcast remains available when interface enumeration is restricted.
    }

    for (final target in targets) {
      try {
        socket.send(request, InternetAddress(target), discoveryPort);
      } on SocketException {
        // A failed interface broadcast should not prevent trying other networks.
      }
    }

    await Future<void>.delayed(timeout);
    socket.close();
    final results = found.values.toList()
      ..sort((left, right) => left.name.toLowerCase().compareTo(right.name.toLowerCase()));
    return results;
  }
}
