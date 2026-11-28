// Desk tab: PhoneBox-powered PC panel — Claude Code approvals, PC stats, media, volume, shortcuts.
// Data comes from the PhoneBox desktop agent (github.com/ersinkoc/phonebox) through DeskController.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'phonebox/desk_controller.dart';
import 'phonebox/pair_link.dart';
import 'phonebox/phonebox_client.dart';

class _K {
  static const bg = Color(0xFF0B0F14);
  static const panel = Color(0xF0121820);
  static const inset = Color(0xFF0C1219);
  static const line = Color(0xFF2A3544);
  static const text = Color(0xFFE8EEF6);
  static const muted = Color(0xFF8B98A8);
  static const accent = Color(0xFF3D8BFD);
  static const ok = Color(0xFF3DD68C);
  static const warn = Color(0xFFF5C542);
  static const bad = Color(0xFFFF6B6B);
  static const btn = Color(0xFF1B2734);

  static Color load(double? pct) =>
      pct == null ? muted : (pct < 60 ? ok : (pct < 85 ? warn : bad));
}

String _rate(double bps) {
  const u = ['B/s', 'KB/s', 'MB/s', 'GB/s'];
  var v = bps;
  var i = 0;
  while (v >= 1000 && i < u.length - 1) {
    v /= 1000;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 && i > 0 ? 1 : 0)} ${u[i]}';
}

String _pct(double? v) => v == null ? '–' : '${v.round()}%';

class DeskPage extends StatefulWidget {
  const DeskPage({super.key, required this.desk});
  final DeskController desk;

  @override
  State<DeskPage> createState() => _DeskPageState();
}

class _DeskPageState extends State<DeskPage> {
  DeskController get d => widget.desk;
  double? _dragVolume;

  @override
  void initState() {
    super.initState();
    d.addListener(_changed);
    unawaited(d.ensureLoaded());
  }

  @override
  void dispose() {
    d.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final body = d.link == DeskLink.unpaired
        ? [_pairCard()]
        : [
            _headerCard(),
            for (final a in d.approvals) ...[const SizedBox(height: 14), _approvalCard(a)],
            const SizedBox(height: 14),
            _statsCard(),
            const SizedBox(height: 14),
            _mediaCard(),
            if (d.shortcuts.isNotEmpty) ...[const SizedBox(height: 14), _shortcutsCard()],
          ];
    return ColoredBox(
      color: _K.bg,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 36),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Desk',
                    style: TextStyle(color: _K.text, fontSize: 28, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Your PC, through PhoneBox',
                    style: TextStyle(color: _K.muted, fontSize: 14),
                  ),
                  const SizedBox(height: 16),
                  ...body,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _card({required Widget child, Color? border}) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: _K.panel,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: border ?? _K.line),
    ),
    child: child,
  );

  Widget _title(String t, {Widget? trailing}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      children: [
        Expanded(
          child: Text(
            t,
            style: const TextStyle(color: _K.text, fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
        ?trailing,
      ],
    ),
  );

  // ---- pairing --------------------------------------------------------------------------------------------

  Widget _pairCard() => _card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title('Pair with your PC'),
        const Text(
          '1. Install PhoneBox on your computer (github.com/ersinkoc/phonebox).\n'
          '2. In PhoneBox settings, turn on Wi-Fi pairing and show the QR code.\n'
          '3. Scan it here. Check that the code on the PC matches the one shown.',
          style: TextStyle(color: _K.muted, fontSize: 14, height: 1.5),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              onPressed: _scan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan QR code'),
            ),
            OutlinedButton(onPressed: _paste, child: const Text('Paste link')),
          ],
        ),
      ],
    ),
  );

  Future<void> _scan() async {
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const _ScanPage(), fullscreenDialog: true),
    );
    if (raw != null) await _confirmAndPair(raw);
  }

  Future<void> _paste() async {
    final ctl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Paste pairing link'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'https://ersinkoc.github.io/phonebox/pair/#…'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Pair')),
        ],
      ),
    );
    ctl.dispose();
    if (raw != null && raw.trim().isNotEmpty) await _confirmAndPair(raw);
  }

  Future<void> _confirmAndPair(String raw) async {
    final link = PairLink.parse(raw);
    if (link == null) {
      _toast('That is not a PhoneBox pairing link.');
      return;
    }
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Pair with ${link.computerName}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('The computer should show this check code:'),
            const SizedBox(height: 12),
            Text(
              link.checkCode,
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: 2),
            ),
            const SizedBox(height: 12),
            Text('Addresses: ${link.hosts.join(', ')}  ·  port ${link.port}'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('It matches')),
        ],
      ),
    );
    if (go != true) return;
    try {
      await d.pair(link);
      _toast('Paired with ${link.computerName}.');
    } on PairingFailure catch (e) {
      _toast(e.message, seconds: 8);
    } catch (e) {
      _toast('Pairing failed: $e', seconds: 8);
    }
  }

  void _toast(String msg, {int seconds = 4}) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(msg), duration: Duration(seconds: seconds)),
    );
  }

  // ---- header ---------------------------------------------------------------------------------------------

  Widget _headerCard() {
    final (label, color) = switch (d.link) {
      DeskLink.online => ('Online', _K.ok),
      DeskLink.connecting => ('Connecting…', _K.warn),
      DeskLink.offline => ('Offline', _K.bad),
      DeskLink.unpaired => ('Not paired', _K.muted),
    };
    final name = d.host.isNotEmpty ? d.host : (d.computer?.name ?? '');
    return _card(
      child: Row(
        children: [
          const Icon(Icons.desktop_windows_outlined, color: _K.accent, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _K.text, fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 6),
                    Text(label, style: TextStyle(color: color, fontSize: 13)),
                    if (d.pingMs != null) ...[
                      const SizedBox(width: 10),
                      Text(
                        'ping ${d.pingMs!.round()} ms',
                        style: const TextStyle(color: _K.muted, fontSize: 13),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: _K.muted),
            onSelected: (v) async {
              if (v == 'unpair') await d.unpair();
            },
            itemBuilder: (_) => const [PopupMenuItem(value: 'unpair', child: Text('Unpair'))],
          ),
        ],
      ),
    );
  }

  // ---- approvals ------------------------------------------------------------------------------------------

  Widget _approvalCard(Approval a) {
    final left = ((a.expiresAt - d.agentNow) / 1000).ceil();
    final src = a.source.isEmpty ? 'Agent' : a.source;
    return _card(
      border: a.highRisk ? _K.bad : _K.warn,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title(
            a.kind == 'question' ? '$src asks' : '$src wants to run ${a.tool}',
            trailing: Text(
              left > 0 ? '${left}s' : '',
              style: const TextStyle(color: _K.muted, fontSize: 13),
            ),
          ),
          if (a.project.isNotEmpty)
            Text(a.project, style: const TextStyle(color: _K.muted, fontSize: 13)),
          if (a.description != null && a.description!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(a.description!, style: const TextStyle(color: _K.text, fontSize: 14)),
          ],
          if (a.detail.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: _K.inset, borderRadius: BorderRadius.circular(10)),
              child: Text(
                a.detail,
                maxLines: 8,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _K.text, fontFamily: 'Menlo', fontSize: 12.5),
              ),
            ),
          ],
          if (a.highRisk) ...[
            const SizedBox(height: 8),
            const Text(
              'High-risk change: Allow asks you to confirm.',
              style: TextStyle(color: _K.bad, fontSize: 13),
            ),
          ],
          const SizedBox(height: 12),
          if (a.kind == 'question')
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final o in a.options)
                  FilledButton.tonal(
                    onPressed: () => d.decide(a, 'answer', value: o.value),
                    child: Text(o.label.isEmpty ? o.value : o.label),
                  ),
                if (a.options.isEmpty)
                  OutlinedButton(onPressed: () => d.decide(a, 'skip'), child: const Text('Got it')),
              ],
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: _K.ok, foregroundColor: Colors.black),
                  onPressed: () => _allow(a),
                  child: const Text('Allow'),
                ),
                if (a.always && d.agentNow >= a.alwaysNotBefore)
                  OutlinedButton(
                    onPressed: () => d.decide(a, 'always'),
                    child: const Text('Always allow'),
                  ),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: _K.bad, foregroundColor: Colors.black),
                  onPressed: () => d.decide(a, 'deny'),
                  child: const Text('Deny'),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _allow(Approval a) async {
    if (a.highRisk) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Allow a high-risk change?'),
          content: Text(a.detail, maxLines: 10, overflow: TextOverflow.ellipsis),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Allow')),
          ],
        ),
      );
      if (sure != true) return;
    }
    if (!await d.decide(a, 'allow')) _toast('The prompt has already ended.');
  }

  // ---- PC stats -------------------------------------------------------------------------------------------

  Widget _statsCard() {
    final pc = d.pc;
    if (pc == null) {
      return _card(
        child: Text(
          d.link == DeskLink.online ? 'Waiting for the first reading…' : 'No data from the PC yet.',
          style: const TextStyle(color: _K.muted),
        ),
      );
    }
    final gpu = pc.gpu;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('PC stats'),
          _meter(
            'CPU',
            pc.cpu,
            pc.cpuTemp == null ? pc.cpuName : '${pc.cpuTemp!.round()} °C · ${pc.cpuName}',
          ),
          _meter(
            'RAM',
            pc.ramPct,
            '${pc.ramUsedGb.toStringAsFixed(1)} / ${pc.ramTotalGb.toStringAsFixed(1)} GB',
          ),
          if (gpu != null)
            _meter(
              'GPU',
              gpu.util,
              [
                if (gpu.temp != null) '${gpu.temp!.round()} °C',
                if (gpu.vramUsed != null && gpu.vramTotal != null)
                  '${(gpu.vramUsed! / 1024).toStringAsFixed(1)} / ${(gpu.vramTotal! / 1024).toStringAsFixed(1)} GB',
                gpu.name,
              ].join(' · '),
            ),
          for (final disk in pc.disks.take(4))
            _meter(
              disk.name,
              disk.pct,
              '${disk.usedGb.round()} / ${disk.totalGb.round()} GB',
            ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Icon(Icons.south, size: 16, color: _K.ok),
              Text(' ${_rate(pc.netDownBps)}', style: const TextStyle(color: _K.text)),
              const SizedBox(width: 16),
              const Icon(Icons.north, size: 16, color: _K.accent),
              Text(' ${_rate(pc.netUpBps)}', style: const TextStyle(color: _K.text)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _meter(String label, double? pct, String sub) {
    final c = _K.load(pct);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _K.text, fontWeight: FontWeight.w600),
                ),
              ),
              Text(_pct(pct), style: TextStyle(color: c, fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: pct == null ? 0 : (pct / 100).clamp(0, 1),
              minHeight: 6,
              color: c,
              backgroundColor: _K.inset,
            ),
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _K.muted, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  // ---- media + volume -------------------------------------------------------------------------------------

  Widget _mediaCard() {
    final m = d.media;
    final a = d.audio;
    final vol = _dragVolume ?? (a?.volume.toDouble() ?? 0);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('Media'),
          Text(
            m != null && m.hasTrack ? m.title : 'Nothing playing',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: _K.text, fontSize: 16, fontWeight: FontWeight.w600),
          ),
          if (m != null && m.hasTrack)
            Text(
              [m.artist, m.app].where((s) => s.isNotEmpty).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _K.muted, fontSize: 13),
            ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                iconSize: 32,
                color: _K.text,
                onPressed: () => d.mediaAction('prev'),
                icon: const Icon(Icons.skip_previous),
              ),
              IconButton.filled(
                iconSize: 36,
                onPressed: () => d.mediaAction('playpause'),
                icon: Icon(m?.playing == true ? Icons.pause : Icons.play_arrow),
              ),
              IconButton(
                iconSize: 32,
                color: _K.text,
                onPressed: () => d.mediaAction('next'),
                icon: const Icon(Icons.skip_next),
              ),
            ],
          ),
          if (a != null && a.canControl)
            Row(
              children: [
                IconButton(
                  color: a.muted ? _K.bad : _K.text,
                  onPressed: () => d.volumeOp('mute'),
                  icon: Icon(a.muted ? Icons.volume_off : Icons.volume_up),
                ),
                Expanded(
                  child: Slider(
                    value: vol.clamp(0, 100),
                    max: 100,
                    onChanged: (v) => setState(() => _dragVolume = v),
                    onChangeEnd: (v) async {
                      await d.setVolume(v.round());
                      if (mounted) setState(() => _dragVolume = null);
                    },
                  ),
                ),
                SizedBox(
                  width: 40,
                  child: Text(
                    '${vol.round()}',
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: _K.text),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  // ---- shortcuts ------------------------------------------------------------------------------------------

  Widget _shortcutsCard() => _card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('Shortcuts'),
        LayoutBuilder(
          builder: (context, box) {
            final cols = (box.maxWidth / 110).floor().clamp(2, 6);
            final w = (box.maxWidth - (cols - 1) * 10) / cols;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final s in d.shortcuts)
                  SizedBox(
                    width: w,
                    height: 76,
                    child: Material(
                      color: _K.btn,
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () async {
                          if (!await d.runShortcut(s.id)) _toast('"${s.label}" did not run.');
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                s.icon.isEmpty ? '▶' : s.icon,
                                maxLines: 1,
                                overflow: TextOverflow.clip,
                                style: const TextStyle(fontSize: 22),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                s.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: _K.text, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    ),
  );
}

class _ScanPage extends StatefulWidget {
  const _ScanPage();
  @override
  State<_ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<_ScanPage> {
  bool _done = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(title: const Text('Scan PhoneBox QR code')),
    body: MobileScanner(
      onDetect: (capture) {
        if (_done) return;
        for (final b in capture.barcodes) {
          final v = b.rawValue;
          if (v != null && PairLink.parse(v) != null) {
            _done = true;
            Navigator.of(context).pop(v);
            return;
          }
        }
      },
    ),
  );
}
