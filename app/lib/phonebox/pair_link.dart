// PhoneBox pairing link, parsed with the same rules as PhoneBox's own iOS app
// (ios/PhoneBox/PhoneBoxKit/Sources/PhoneBoxKit/PairLink.swift, MIT, github.com/ersinkoc/phonebox).
//
// Accepted forms:
//   https://ersinkoc.github.io/phonebox/pair/#v=1&pc=…&fp=…&port=…&h=…&c=…   (the QR code)
//   phonebox://pair?v=1&pc=…&fp=…&port=…&h=…&c=…                         (the "Open in PhoneBox" link)
//
// fp is the SHA-256 of the agent's self-signed TLS certificate (hex), c the one-time pairing code that
// POST /api/pair/claim trades for the agent's Wi-Fi token.

class PairLink {
  const PairLink({
    required this.computerName,
    required this.fingerprint,
    required this.port,
    required this.hosts,
    required this.code,
  });

  final String computerName;
  final String fingerprint;
  final int port;
  final List<String> hosts;
  final String code;

  /// The check code shown beside the QR code on the computer: first 8 hex characters, "A1B2 C3D4".
  String get checkCode => checkCodeFor(fingerprint);

  static String checkCodeFor(String fingerprint) {
    final p = fingerprint.length >= 8
        ? fingerprint.substring(0, 8).toUpperCase()
        : fingerprint.toUpperCase();
    return p.length == 8 ? '${p.substring(0, 4)} ${p.substring(4)}' : p;
  }

  static PairLink? parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();

    String raw;
    if (scheme == 'https' &&
        host == 'ersinkoc.github.io' &&
        uri.path.startsWith('/phonebox/pair')) {
      if (!uri.hasFragment) return null;
      raw = uri.fragment;
    } else if (scheme == 'phonebox' && host == 'pair') {
      if (!uri.hasQuery) return null;
      raw = uri.query;
    } else {
      return null;
    }

    final f = _parseQuery(raw);
    if (f['v'] != '1') return null;
    final fp = f['fp'];
    if (fp == null || !isFingerprint(fp)) return null;
    final port = int.tryParse(f['port'] ?? '');
    if (port == null || port < 1 || port > 65535) return null;
    final code = f['c'];
    if (code == null || !isPairingCode(code)) return null;

    final hosts = (f['h'] ?? '')
        .split(',')
        .map((h) => h.trim())
        .where(isLocalAddress)
        .take(8)
        .toList();
    if (hosts.isEmpty) return null;

    final name = _cleanName(f['pc'] ?? '').trim();
    return PairLink(
      computerName: name.isEmpty ? 'your computer' : name,
      fingerprint: fp.toLowerCase(),
      port: port,
      hosts: hosts,
      code: code,
    );
  }

  /// Private IPv4 (10/8, 172.16/12, 192.168/16) and Tailscale (100.64/10) only.
  static bool isLocalAddress(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final o = <int>[];
    for (final p in parts) {
      if (p.isEmpty || p.length > 3 || !RegExp(r'^\d+$').hasMatch(p)) {
        return false;
      }
      final v = int.parse(p);
      if (v > 255) return false;
      o.add(v);
    }
    return o[0] == 10 ||
        (o[0] == 172 && o[1] >= 16 && o[1] <= 31) ||
        (o[0] == 192 && o[1] == 168) ||
        (o[0] == 100 && o[1] >= 64 && o[1] <= 127);
  }

  static bool isFingerprint(String v) =>
      v.length == 64 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(v);

  static bool isPairingCode(String v) =>
      v.length >= 16 && v.length <= 64 && RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(v);

  static Map<String, String> _parseQuery(String raw) {
    final out = <String, String>{};
    for (final part in raw.split('&')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      final value = part.substring(i + 1);
      String decoded;
      try {
        decoded = Uri.decodeComponent(value); // '+' stays a plus, like PhoneBox
      } catch (_) {
        decoded = value;
      }
      out[part.substring(0, i)] = decoded;
    }
    return out;
  }

  static String _cleanName(String raw) {
    final b = StringBuffer();
    var n = 0;
    for (final r in raw.runes) {
      if (r < 0x20) continue;
      if (n >= 64) break;
      b.writeCharCode(r);
      n++;
    }
    return b.toString();
  }
}
