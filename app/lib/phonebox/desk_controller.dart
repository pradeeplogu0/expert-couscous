// Live data from the paired PhoneBox agent for the Desk and Camera tabs.
//
// Polls only while one of those tabs is on screen (PhoneBox's iOS app has no live stream either):
//   GET /api/state      every second  → pc, media, audio, ping, cfgVersion
//   GET /api/approvals  every 2 s     → Claude Code / Codex / OpenCode permission prompts
//   GET /api/config     on first load and whenever cfgVersion changes → shortcuts, pages (camera widgets)
// JSON is camelCase (the agent sets JsonNamingPolicy.CamelCase).

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'pair_link.dart';
import 'phonebox_client.dart';

double? _d(Object? v) => v is num ? v.toDouble() : null;
int? _i(Object? v) => v is num ? v.toInt() : null;
String _s(Object? v) => v is String ? v : '';
Map<String, Object?> _m(Object? v) =>
    v is Map ? v.map((k, val) => MapEntry('$k', val)) : const {};
List<Object?> _l(Object? v) => v is List ? v : const [];

class PcStats {
  PcStats(Map<String, Object?> j)
    : cpu = _d(j['cpu']),
      cpuTemp = _d(j['cpuTemp']),
      cpuName = _s(j['cpuName']),
      ramUsedGb = _d(j['ramUsedGb']) ?? 0,
      ramTotalGb = _d(j['ramTotalGb']) ?? 0,
      netDownBps = _d(j['netDownBps']) ?? 0,
      netUpBps = _d(j['netUpBps']) ?? 0,
      uptimeSec = _i(j['uptimeSec']) ?? 0,
      gpu = j['gpu'] is Map ? GpuStats(_m(j['gpu'])) : null,
      disks = _l(j['disks'])
          .map(_m)
          .map((d) => DiskStats(_s(d['name']), _d(d['usedGb']) ?? 0, _d(d['totalGb']) ?? 0))
          .toList();

  final double? cpu, cpuTemp;
  final String cpuName;
  final double ramUsedGb, ramTotalGb, netDownBps, netUpBps;
  final int uptimeSec;
  final GpuStats? gpu;
  final List<DiskStats> disks;

  double? get ramPct => ramTotalGb > 0 ? ramUsedGb / ramTotalGb * 100 : null;
}

class GpuStats {
  GpuStats(Map<String, Object?> j)
    : name = _s(j['name']),
      util = _d(j['util']),
      temp = _d(j['temp']),
      vramUsed = _d(j['vramUsed']),
      vramTotal = _d(j['vramTotal']);
  final String name;
  final double? util, temp, vramUsed, vramTotal;
}

class DiskStats {
  const DiskStats(this.name, this.usedGb, this.totalGb);
  final String name;
  final double usedGb, totalGb;
  double get pct => totalGb > 0 ? usedGb / totalGb * 100 : 0;
}

class MediaInfo {
  MediaInfo(Map<String, Object?> j)
    : app = _s(j['app']),
      title = _s(j['title']),
      artist = _s(j['artist']),
      playing = j['playing'] == true,
      posMs = _i(j['posMs']) ?? 0,
      durMs = _i(j['durMs']) ?? 0;
  final String app, title, artist;
  final bool playing;
  final int posMs, durMs;
  bool get hasTrack => title.isNotEmpty;
}

class AudioInfo {
  AudioInfo(Map<String, Object?> j)
    : volume = _i(j['volume']) ?? 0,
      muted = j['muted'] == true,
      canControl = j['canControl'] != false;
  final int volume;
  final bool muted, canControl;
}

class ApprovalOption {
  const ApprovalOption(this.value, this.label);
  final String value, label;
}

class Approval {
  Approval(Map<String, Object?> j)
    : id = _s(j['id']),
      source = _s(j['source']),
      project = _s(j['project']),
      tool = _s(j['tool']),
      detail = _s(j['detail']),
      description = j['description'] as String?,
      kind = j['kind'] == 'question' ? 'question' : 'permission',
      expiresAt = _i(j['expiresAt']) ?? 0,
      always = j['always'] == true,
      alwaysNotBefore = _i(j['alwaysNotBefore']) ?? 0,
      highRisk = j['highRisk'] == true,
      options = _l(j['options'])
          .map(_m)
          .map((o) => ApprovalOption(_s(o['value']), _s(o['label'])))
          .where((o) => o.value.isNotEmpty)
          .toList();

  final String id, source, project, tool, detail, kind;
  final String? description;
  final int expiresAt, alwaysNotBefore;
  final bool always, highRisk;
  final List<ApprovalOption> options;
}

class Shortcut {
  Shortcut(Map<String, Object?> j)
    : id = _s(j['id']),
      label = _s(j['label']),
      icon = _s(j['icon']),
      toggle = j['toggle'] == true;
  final String id, label, icon;
  final bool toggle;
}

/// A Camera widget on one of this phone's enabled PhoneBox pages: `/api/camera?widget=<key>`.
class CameraWidgetRef {
  const CameraWidgetRef(this.key, this.pageTitle, this.fps);
  final String key; // "pageId/widgetId" or "pageId/stackId:cardId"
  final String pageTitle;
  final int fps;
}

enum DeskLink { unpaired, connecting, online, offline }

class DeskController extends ChangeNotifier {
  DeskController({PhoneBoxStore? store}) : _store = store ?? PhoneBoxStore();

  final PhoneBoxStore _store;
  PhoneBoxClient? _client;
  PairedComputer? computer;
  DeskLink link = DeskLink.unpaired;
  bool _loaded = false;
  bool _active = false;
  Timer? _timer;
  int _tick = 0;
  bool _busy = false;
  String _cfgVersion = '';
  int _agentClockOffsetMs = 0; // agent now - phone now

  PcStats? pc;
  MediaInfo? media;
  AudioInfo? audio;
  double? pingMs;
  String host = '';
  List<Approval> approvals = const [];
  List<Shortcut> shortcuts = const [];
  List<CameraWidgetRef> cameras = const [];
  String? lastError;

  PhoneBoxClient? get client => _client;

  /// The agent's clock in epoch ms (approval countdowns compare against it, like PhoneBox does).
  int get agentNow => DateTime.now().millisecondsSinceEpoch + _agentClockOffsetMs;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final saved = await _store.load();
    if (saved != null) await _use(saved);
  }

  Future<void> _use(PairedComputer c) async {
    _client?.close();
    computer = c;
    _client = PhoneBoxClient(c, await PhoneBoxStore.deviceId());
    link = DeskLink.connecting;
    _cfgVersion = '';
    notifyListeners();
    _restartTimer();
  }

  /// Pair from a scanned or pasted PhoneBox link. Throws [PairingFailure] with a readable message.
  Future<void> pair(PairLink linkData) async {
    final c = await PhoneBoxClient.claim(linkData);
    await _store.save(c);
    await _use(c);
  }

  Future<void> unpair() async {
    _timer?.cancel();
    _client?.close();
    _client = null;
    computer = null;
    link = DeskLink.unpaired;
    pc = null;
    media = null;
    audio = null;
    approvals = const [];
    shortcuts = const [];
    cameras = const [];
    await _store.clear();
    notifyListeners();
  }

  /// The Desk or Camera tab is on screen (and the app is in the foreground).
  set active(bool on) {
    if (_active == on) return;
    _active = on;
    _restartTimer();
  }

  void _restartTimer() {
    _timer?.cancel();
    _timer = null;
    if (!_active || _client == null) return;
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  Future<void> _poll() async {
    final c = _client;
    if (c == null || _busy) return;
    _busy = true;
    try {
      final st = await c.getJson('/api/state');
      if (!identical(c, _client)) return;
      if (st is Map) {
        final j = _m(st);
        link = DeskLink.online;
        lastError = null;
        host = _s(j['host']);
        pc = j['pc'] is Map ? PcStats(_m(j['pc'])) : null;
        media = j['media'] is Map ? MediaInfo(_m(j['media'])) : null;
        audio = j['audio'] is Map ? AudioInfo(_m(j['audio'])) : null;
        pingMs = _d(_m(j['ping'])['ms']);
        final v = _s(j['cfgVersion']);
        if (v != _cfgVersion) {
          _cfgVersion = v;
          await _loadConfig(c);
        }
      } else {
        link = DeskLink.offline;
      }
      if (link == DeskLink.online && _tick++ % 2 == 0) await _loadApprovals(c);
      notifyListeners();
    } finally {
      _busy = false;
    }
  }

  Future<void> _loadApprovals(PhoneBoxClient c) async {
    final j = await c.getJson('/api/approvals');
    if (j is! Map) return;
    final now = _i(j['now']);
    if (now != null) _agentClockOffsetMs = now - DateTime.now().millisecondsSinceEpoch;
    approvals = _l(j['items']).map(_m).map(Approval.new).where((a) => a.id.isNotEmpty).toList();
  }

  Future<void> _loadConfig(PhoneBoxClient c) async {
    final j = await c.getJson('/api/config');
    if (j is! Map) return;
    final cfg = _m(_m(j)['config']);
    shortcuts = _l(cfg['shortcuts']).map(_m).map(Shortcut.new).where((s) => s.id.isNotEmpty).toList();
    final fpsById = {
      for (final cam in _l(cfg['cameras']).map(_m)) _s(cam['id']): _i(cam['fps']) ?? 5,
    };
    final found = <CameraWidgetRef>[];
    for (final p in _l(cfg['pages']).map(_m)) {
      if (p['enabled'] == false) continue;
      final pageId = _s(p['id']);
      for (final w in _l(p['widgets']).map(_m)) {
        if (_s(w['type']) != 'camera') continue;
        final camId = _s(_m(w['options'])['camera']);
        found.add(CameraWidgetRef('$pageId/${_s(w['id'])}', _s(p['title']), fpsById[camId] ?? 5));
      }
    }
    cameras = found;
  }

  // ---- actions --------------------------------------------------------------------------------------------

  Future<bool> _act(String path) async {
    final c = _client;
    if (c == null) return false;
    final ok = await c.post(path);
    if (!ok) lastError = 'The computer did not accept that.';
    unawaited(_poll());
    return ok;
  }

  Future<bool> mediaAction(String action) => _act('/api/media/$action'); // playpause, next, prev
  Future<bool> volumeOp(String op) => _act('/api/volume?op=$op'); // up, down, mute
  Future<bool> setVolume(int level) => _act('/api/volume?level=${level.clamp(0, 100)}');
  Future<bool> runShortcut(String id) => _act('/api/run/${Uri.encodeComponent(id)}');

  Future<bool> decide(Approval a, String decision, {String? value}) async {
    final q = StringBuffer('decision=${Uri.encodeQueryComponent(decision)}');
    if (value != null) q.write('&value=${Uri.encodeQueryComponent(value)}');
    final ok = await _act('/api/approvals/${Uri.encodeComponent(a.id)}?$q');
    if (ok) {
      approvals = approvals.where((x) => x.id != a.id).toList();
      notifyListeners();
    }
    return ok;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _client?.close();
    super.dispose();
  }
}
