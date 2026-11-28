// Client for the PhoneBox desktop agent's Wi-Fi API (github.com/ersinkoc/phonebox, MIT).
//
// Mirrors PhoneBox's own iOS companion (Networking/AgentClient.swift, PinnedSession.swift,
// Pairing/PairingService.swift):
// - HTTPS to the agent's Wi-Fi port (8766 by default), trusting exactly one certificate: the one whose SHA-256
//   is in the pairing QR code. No system trust store, no fallback.
// - Pairing trades the QR code's one-time code for a token: POST /api/pair/claim {"code": …}.
// - Every other request carries Authorization: Bearer <token> and the X-PhoneBox-* headers.
// - A POST is never resent to a second address once a connection was made (it may already have run a command).
//
// PhoneBox's phone API is internal and can change between PhoneBox releases.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pair_link.dart';

const String kPhoneBoxAppVersion = '1.0.0';
const String kPhoneBoxModel = 'WatchLab (iPhone)';

class PairedComputer {
  const PairedComputer({
    required this.name,
    required this.hosts,
    required this.port,
    required this.token,
    required this.fingerprint,
  });

  final String name;
  final List<String> hosts;
  final int port;
  final String token;
  final String fingerprint;

  Map<String, Object> toJson() => {
    'name': name,
    'hosts': hosts,
    'port': port,
    'token': token,
    'fingerprint': fingerprint,
  };

  static PairedComputer? fromJson(Object? j) {
    if (j is! Map) return null;
    final hosts = (j['hosts'] as List?)?.whereType<String>().toList() ?? [];
    final port = j['port'];
    final token = j['token'];
    final fp = j['fingerprint'];
    if (hosts.isEmpty || port is! int || token is! String || fp is! String) {
      return null;
    }
    return PairedComputer(
      name: (j['name'] as String?) ?? 'your computer',
      hosts: hosts,
      port: port,
      token: token,
      fingerprint: fp,
    );
  }
}

class PhoneBoxReply {
  const PhoneBoxReply(this.status, this.contentType, this.body);
  final int status;
  final String? contentType;
  final List<int> body;

  bool get ok => status >= 200 && status < 300;
  Object? get json {
    try {
      return jsonDecode(utf8.decode(body));
    } catch (_) {
      return null;
    }
  }
}

class PairingFailure implements Exception {
  const PairingFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Where the pairing lives: the token in the Keychain, a random device id in preferences.
class PhoneBoxStore {
  PhoneBoxStore({FlutterSecureStorage? secure})
    : _secure = secure ?? const FlutterSecureStorage();

  static const _kPairing = 'phonebox_pairing_v1';
  static const _kDevice = 'phonebox_device_id';
  final FlutterSecureStorage _secure;

  Future<PairedComputer?> load() async {
    try {
      final raw = await _secure.read(key: _kPairing);
      return raw == null ? null : PairedComputer.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> save(PairedComputer c) =>
      _secure.write(key: _kPairing, value: jsonEncode(c.toJson()));

  Future<void> clear() async {
    try {
      await _secure.delete(key: _kPairing);
    } catch (_) {}
  }

  /// A stable random id: PhoneBox keeps a layout per device, keyed by it.
  static Future<String> deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_kDevice);
    if (id == null || id.isEmpty) {
      final r = math.Random.secure();
      id = List.generate(16, (_) => r.nextInt(256))
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      await prefs.setString(_kDevice, id);
    }
    return id;
  }
}

String certSha256(X509Certificate cert) => sha256.convert(cert.der).toString();

/// An HttpClient that accepts exactly the certificate with this SHA-256 and nothing else.
HttpClient pinnedHttpClient(String pin, {Duration timeout = const Duration(seconds: 8)}) {
  final want = pin.toLowerCase();
  final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
    ..connectionTimeout = timeout
    ..idleTimeout = const Duration(seconds: 15)
    ..userAgent = 'WatchLab/$kPhoneBoxAppVersion';
  // With no trusted roots every certificate fails normal validation, so this is always asked:
  // it is the only thing that decides trust.
  client.badCertificateCallback = (cert, host, port) => certSha256(cert) == want;
  return client;
}

class PhoneBoxClient {
  PhoneBoxClient(this.computer, this.deviceId)
    : _http = pinnedHttpClient(computer.fingerprint);

  final PairedComputer computer;
  final String deviceId;
  final HttpClient _http;
  String? _lastGoodHost;

  /// GET or POST to the agent. Null when no address answered.
  Future<PhoneBoxReply?> request(
    String method,
    String pathAndQuery, {
    Object? jsonBody,
    Duration? timeout,
  }) async {
    final upper = method.toUpperCase();
    if ((upper != 'GET' && upper != 'POST') || !pathAndQuery.startsWith('/')) {
      return null;
    }
    final hosts = [
      ?_lastGoodHost,
      ...computer.hosts.where((h) => h != _lastGoodHost),
    ];
    for (final host in hosts) {
      final uri = Uri.parse('https://$host:${computer.port}$pathAndQuery');
      HttpClientRequest req;
      try {
        req = await _http.openUrl(upper, uri);
      } on SocketException {
        continue; // never connected: safe to try the next address, even for a POST
      } on HandshakeException {
        continue; // wrong certificate at this address
      } on TimeoutException {
        continue;
      }
      try {
        _identify(req);
        if (jsonBody != null) {
          req.headers.contentType = ContentType.json;
          req.add(utf8.encode(jsonEncode(jsonBody)));
        }
        final res = await req.close().timeout(
          timeout ?? Duration(seconds: upper == 'POST' ? 30 : 8),
        );
        final bytes = await res
            .fold<List<int>>(<int>[], (a, b) => a..addAll(b))
            .timeout(const Duration(seconds: 30));
        _lastGoodHost = host;
        return PhoneBoxReply(res.statusCode, res.headers.contentType?.mimeType, bytes);
      } catch (_) {
        if (upper == 'POST') return null; // may already have run: never resend elsewhere
        continue;
      }
    }
    return null;
  }

  Future<Object?> getJson(String path) async {
    final r = await request('GET', path);
    return r != null && r.ok ? r.json : null;
  }

  Future<bool> post(String path, {Object? jsonBody}) async {
    final r = await request('POST', path, jsonBody: jsonBody);
    return r != null && r.ok;
  }

  void _identify(HttpClientRequest req) {
    req.headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer ${computer.token}')
      ..set('X-PhoneBox-App', kPhoneBoxAppVersion)
      ..set('X-PhoneBox-Platform', 'ios')
      ..set('X-PhoneBox-Device', deviceId)
      ..set('X-PhoneBox-Model', kPhoneBoxModel);
  }

  void close() => _http.close(force: true);

  /// Trades a pairing link's one-time code for the agent's token. The certificate is pinned while connecting
  /// (before the code is sent) and the answer's fingerprint is checked again before anything is saved.
  static Future<PairedComputer> claim(PairLink link) async {
    final http = pinnedHttpClient(link.fingerprint);
    var failure = PairingFailure(
      'Could not reach ${link.computerName} at ${link.hosts.join(', ')}. Check the phone is on the same Wi-Fi '
      '(or Tailscale), Wi-Fi pairing is on in PhoneBox, and iOS allowed Watch Lab to use the local network.',
    );
    try {
      for (final host in link.hosts) {
        final uri = Uri.parse('https://$host:${link.port}/api/pair/claim');
        HttpClientResponse res;
        try {
          final req = await http.postUrl(uri);
          req.headers
            ..contentType = ContentType.json
            ..set('X-PhoneBox-Model', kPhoneBoxModel)
            ..set('X-PhoneBox-App', kPhoneBoxAppVersion)
            ..set('X-PhoneBox-Platform', 'ios');
          req.add(utf8.encode(jsonEncode({'code': link.code})));
          res = await req.close().timeout(const Duration(seconds: 8));
        } on HandshakeException {
          failure = PairingFailure(
            "${link.computerName}'s certificate does not match the QR code, so nothing was saved. "
            "Start again from the computer's QR code.",
          );
          continue;
        } catch (_) {
          continue;
        }
        final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        if (res.statusCode == 403) {
          throw PairingFailure(
            '${link.computerName} refused the pairing code. A code works once and expires after five minutes; '
            'start pairing again on the computer.',
          );
        }
        if (res.statusCode != 200) {
          failure = PairingFailure(
            '${link.computerName} answered with an unexpected status (${res.statusCode}).',
          );
          continue;
        }
        Object? j;
        try {
          j = jsonDecode(utf8.decode(body));
        } catch (_) {}
        if (j is! Map) {
          throw PairingFailure('${link.computerName} sent an incomplete pairing answer.');
        }
        final fp = ((j['fingerprint'] as String?) ?? '').toLowerCase();
        if (fp != link.fingerprint.toLowerCase()) {
          throw PairingFailure(
            "${link.computerName}'s answer is for a different certificate, so nothing was saved.",
          );
        }
        final token = j['token'];
        if (token is! String || token.isEmpty) {
          throw PairingFailure('${link.computerName} sent no token.');
        }
        final port = j['port'] is int ? j['port'] as int : link.port;
        final reported = ((j['hosts'] as List?) ?? const [])
            .whereType<String>()
            .where(PairLink.isLocalAddress)
            .toList();
        return PairedComputer(
          name: link.computerName,
          hosts: reported.isEmpty ? link.hosts : reported,
          port: port,
          token: token,
          fingerprint: fp,
        );
      }
      throw failure;
    } finally {
      http.close(force: true);
    }
  }
}
