// Camera tab: security-panel view of PhoneBox Camera widgets (e.g. the DFRobot ESP32-S3 AI Camera streaming RTSP).
// PhoneBox turns each RTSP camera into JPEG frames (ffmpeg, 1–10 fps); the camera's address and password stay on the PC.
//   GET /api/camera?widget=<pageId/widgetId>  → 200 image/jpeg, 204 (no newer frame), or JSON {state}
// A camera only runs while a Camera widget on an enabled PhoneBox page for this phone asks for it.

import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'phonebox/desk_controller.dart';

class _K {
  static const bg = Color(0xFF0B0F14);
  static const panel = Color(0xF0121820);
  static const line = Color(0xFF2A3544);
  static const text = Color(0xFFE8EEF6);
  static const muted = Color(0xFF8B98A8);
  static const ok = Color(0xFF3DD68C);
  static const bad = Color(0xFFFF6B6B);
  static const warn = Color(0xFFF5C542);
}

String _stateText(String s) => switch (s) {
  'pick' => 'This Camera widget has no camera chosen in PhoneBox.',
  'unknown' => 'PhoneBox has no such Camera widget on an enabled page for this phone.',
  'starting' => 'Starting the camera…',
  'busy' => 'PhoneBox is already pulling its maximum number of cameras.',
  'offline' => 'The camera is not answering.',
  'auth' => 'The camera refused the user name or password.',
  'noffmpeg' => 'PhoneBox cannot find ffmpeg on the PC.',
  _ => s.isEmpty ? 'Waiting for a picture…' : 'Camera: $s',
};

class CameraPage extends StatefulWidget {
  const CameraPage({super.key, required this.desk});
  final DeskController desk;

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> {
  DeskController get d => widget.desk;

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
    return ColoredBox(
      color: _K.bg,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 36),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Cameras',
                    style: TextStyle(color: _K.text, fontSize: 28, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Live view through PhoneBox',
                    style: TextStyle(color: _K.muted, fontSize: 14),
                  ),
                  const SizedBox(height: 16),
                  ..._body(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _body() {
    if (d.link == DeskLink.unpaired) {
      return [_note('Pair with your PC on the Desk tab first.')];
    }
    if (d.cameras.isEmpty) {
      return [
        _note(
          'No Camera widget yet. On the PC, in PhoneBox settings:\n'
          '1. General › Cameras: add the ESP32 camera\'s RTSP address (for example rtsp://<camera-ip>:8554/mjpeg/1).\n'
          '2. Add a Camera widget for it to an enabled page of the phone "WatchLab (iPhone)".\n'
          'It appears here as soon as PhoneBox saves the change.',
        ),
      ];
    }
    return [
      LayoutBuilder(
        builder: (context, box) {
          final cols = box.maxWidth >= 900 ? 2 : 1;
          final w = (box.maxWidth - (cols - 1) * 14) / cols;
          return Wrap(
            spacing: 14,
            runSpacing: 14,
            children: [
              for (final cam in d.cameras)
                SizedBox(
                  width: w,
                  child: CameraTile(desk: d, cam: cam, key: ValueKey(cam.key)),
                ),
            ],
          );
        },
      ),
    ];
  }

  Widget _note(String t) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: _K.panel,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: _K.line),
    ),
    child: Text(t, style: const TextStyle(color: _K.muted, fontSize: 14, height: 1.5)),
  );
}

/// One camera: polls frames at the camera's fps while on screen.
class CameraTile extends StatefulWidget {
  const CameraTile({super.key, required this.desk, required this.cam, this.fullscreen = false});
  final DeskController desk;
  final CameraWidgetRef cam;
  final bool fullscreen;

  @override
  State<CameraTile> createState() => _CameraTileState();
}

class _CameraTileState extends State<CameraTile> {
  Uint8List? _frame;
  DateTime? _frameAt;
  String _state = '';
  Timer? _timer;
  bool _busy = false;
  bool _first = true;

  @override
  void initState() {
    super.initState();
    final ms = (1000 / widget.cam.fps.clamp(1, 10)).round();
    _timer = Timer.periodic(Duration(milliseconds: ms), (_) => _pull());
    _pull();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _pull() async {
    final c = widget.desk.client;
    if (c == null || _busy) return;
    _busy = true;
    try {
      final key = Uri.encodeQueryComponent(widget.cam.key);
      final r = await c.request(
        'GET',
        '/api/camera?widget=$key${_first ? '&fresh=1' : ''}',
        timeout: const Duration(seconds: 6),
      );
      if (!mounted) return;
      if (r == null) {
        setState(() => _state = 'PC not answering');
      } else if (r.status == 200 && (r.contentType ?? '').contains('jpeg')) {
        _first = false;
        setState(() {
          _frame = Uint8List.fromList(r.body);
          _frameAt = DateTime.now();
          _state = 'live';
        });
      } else if (r.status != 204) {
        final j = r.json;
        setState(() => _state = j is Map && j['state'] is String ? j['state'] as String : 'error ${r.status}');
      }
    } finally {
      _busy = false;
    }
  }

  bool get _live =>
      _state == 'live' && _frameAt != null && DateTime.now().difference(_frameAt!).inSeconds < 5;

  @override
  Widget build(BuildContext context) {
    final picture = AspectRatio(
      aspectRatio: 4 / 3,
      child: ColoredBox(
        color: Colors.black,
        child: _frame == null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _stateText(_state),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: _K.muted),
                  ),
                ),
              )
            : Image.memory(_frame!, gaplessPlayback: true, fit: BoxFit.contain),
      ),
    );

    final badge = Positioned(
      left: 10,
      top: 10,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: _live ? _K.bad : (_frame == null ? _K.muted : _K.warn),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _live ? 'LIVE' : (_frame == null ? 'NO SIGNAL' : 'STALE'),
              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );

    final stamp = _frameAt == null
        ? null
        : Positioned(
            right: 10,
            bottom: 10,
            child: Text(
              '${_frameAt!.hour.toString().padLeft(2, '0')}:${_frameAt!.minute.toString().padLeft(2, '0')}:${_frameAt!.second.toString().padLeft(2, '0')}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontFeatures: [FontFeature.tabularFigures()],
                shadows: [Shadow(blurRadius: 4)],
              ),
            ),
          );

    final view = Stack(children: [picture, badge, ?stamp]);

    if (widget.fullscreen) return Center(child: view);

    return Container(
      decoration: BoxDecoration(
        color: _K.panel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _live ? _K.ok.withValues(alpha: 0.4) : _K.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                fullscreenDialog: true,
                builder: (_) => Scaffold(
                  backgroundColor: Colors.black,
                  appBar: AppBar(
                    backgroundColor: Colors.black,
                    title: Text(widget.cam.pageTitle.isEmpty ? 'Camera' : widget.cam.pageTitle),
                  ),
                  body: CameraTile(desk: widget.desk, cam: widget.cam, fullscreen: true),
                ),
              ),
            ),
            child: view,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Row(
              children: [
                const Icon(Icons.videocam_outlined, color: _K.muted, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.cam.pageTitle.isEmpty ? widget.cam.key : widget.cam.pageTitle,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _K.text, fontWeight: FontWeight.w600),
                  ),
                ),
                Text('${widget.cam.fps} fps', style: const TextStyle(color: _K.muted, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
