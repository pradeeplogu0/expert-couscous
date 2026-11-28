import 'package:flutter_test/flutter_test.dart';
import 'package:ipad_demo/phonebox/pair_link.dart';

const _fp = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _code = 'AbCdEfGhIjKlMnOp_-12';

void main() {
  test('parses the QR form (data in the fragment)', () {
    final l = PairLink.parse(
      'https://ersinkoc.github.io/phonebox/pair/#v=1&pc=Desk%20PC&fp=$_fp&port=8766&h=192.168.1.5,100.70.1.2&c=$_code',
    )!;
    expect(l.computerName, 'Desk PC');
    expect(l.port, 8766);
    expect(l.hosts, ['192.168.1.5', '100.70.1.2']);
    expect(l.code, _code);
    expect(l.checkCode, '0123 4567');
  });

  test('parses the phonebox:// form', () {
    final l = PairLink.parse('phonebox://pair?v=1&fp=${_fp.toUpperCase()}&port=8766&h=10.0.0.9&c=$_code')!;
    expect(l.fingerprint, _fp);
    expect(l.computerName, 'your computer');
  });

  test('rejects bad links', () {
    // public address only
    expect(PairLink.parse('phonebox://pair?v=1&fp=$_fp&port=8766&h=8.8.8.8&c=$_code'), isNull);
    // wrong version, short fingerprint, bad port, short code, other site
    expect(PairLink.parse('phonebox://pair?v=2&fp=$_fp&port=8766&h=10.0.0.9&c=$_code'), isNull);
    expect(PairLink.parse('phonebox://pair?v=1&fp=abc&port=8766&h=10.0.0.9&c=$_code'), isNull);
    expect(PairLink.parse('phonebox://pair?v=1&fp=$_fp&port=70000&h=10.0.0.9&c=$_code'), isNull);
    expect(PairLink.parse('phonebox://pair?v=1&fp=$_fp&port=8766&h=10.0.0.9&c=short'), isNull);
    expect(PairLink.parse('https://example.com/phonebox/pair/#v=1&fp=$_fp&port=8766&h=10.0.0.9&c=$_code'), isNull);
  });

  test('local address rules', () {
    for (final ok in ['10.1.2.3', '172.16.0.1', '172.31.255.255', '192.168.0.1', '100.64.0.1', '100.127.9.9']) {
      expect(PairLink.isLocalAddress(ok), isTrue, reason: ok);
    }
    for (final bad in ['172.15.0.1', '172.32.0.1', '100.63.0.1', '100.128.0.1', '192.169.0.1', '1.2.3', 'a.b.c.d', '256.1.1.1']) {
      expect(PairLink.isLocalAddress(bad), isFalse, reason: bad);
    }
  });
}
