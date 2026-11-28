// Live end-to-end check of the PhoneBox client against a running agent (not part of the normal test run).
//   set PB_LINK=<pairing link from /api/pair/start>, then: flutter test test_live/phonebox_live_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ipad_demo/phonebox/pair_link.dart';
import 'package:ipad_demo/phonebox/phonebox_client.dart';

void main() {
  test('pair, read state/config, pull a camera frame', () async {
    final raw = Platform.environment['PB_LINK'] ?? const String.fromEnvironment('PB_LINK');
    final link = PairLink.parse(raw);
    expect(link, isNotNull, reason: 'PB_LINK is not a pairing link');

    // A wrong pin must be refused before the code is sent.
    final bad = PairLink(
      computerName: link!.computerName,
      fingerprint: 'f' * 64,
      port: link.port,
      hosts: link.hosts,
      code: link.code,
    );
    await expectLater(PhoneBoxClient.claim(bad), throwsA(isA<PairingFailure>()));

    final pc = await PhoneBoxClient.claim(link);
    stdout.writeln('paired: ${pc.name} ${pc.hosts} port ${pc.port} token ${pc.token.length} chars');

    final c = PhoneBoxClient(pc, 'watchlab-selftest');
    final state = await c.getJson('/api/state') as Map;
    final cpu = (state['pc'] as Map?)?['cpu'];
    stdout.writeln('state: host=${state['host']} cpu=$cpu media=${(state['media'] as Map?)?['title']} '
        'volume=${(state['audio'] as Map?)?['volume']}');
    expect(state['host'], isNotNull);

    final cfg = (await c.getJson('/api/config') as Map)['config'] as Map;
    final cams = [
      for (final p in (cfg['pages'] as List))
        for (final w in ((p as Map)['widgets'] as List? ?? const []))
          if ((w as Map)['type'] == 'camera') '${p['id']}/${w['id']}',
    ];
    stdout.writeln('camera widgets: $cams; shortcuts: ${(cfg['shortcuts'] as List).length}');
    expect(cams, contains('security/cam1'));

    final appr = await c.getJson('/api/approvals') as Map;
    stdout.writeln('approvals: ${(appr['items'] as List).length} pending, agent now=${appr['now']}');

    PhoneBoxReply? frame;
    for (var i = 0; i < 20; i++) {
      frame = await c.request('GET', '/api/camera?widget=security%2Fcam1&fresh=1');
      if (frame != null && frame.status == 200) break;
      stdout.writeln('camera: ${frame?.status} ${frame?.json}');
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    expect(frame?.status, 200);
    expect(frame!.contentType, contains('jpeg'));
    File('${Directory.systemTemp.path}/watchlab_pb_frame.jpg').writeAsBytesSync(frame.body);
    stdout.writeln('camera frame: ${frame.body.length} bytes');
    c.close();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
