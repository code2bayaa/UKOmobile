import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:media_kit/media_kit.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../core/env.dart';
import '../core/http.dart';
import 'prefs.dart';

/// Watch party (movies PRD #11): up to 10 accounts watch one title in sync with camera / mic tiles, chat and
/// emoji. Same protocol as the web (web-app/src/components/party/usePartyRoom.js); see docs/notes.txt
/// "PRD #11 WATCH PARTY". Media goes peer to peer - the relay only carries offers / answers / ICE, which the
/// NEWCOMER starts with every member already in the room. The host's player drives play / pause / seek.
class PartyPeer {
  PartyPeer({required this.sid, this.uid = 0, required this.name, required this.role, required this.device, required this.media});
  final String sid;
  final int uid;
  String name;
  String role;
  String device;
  bool media;
  bool camera = true;
  bool mic = false;
  RTCVideoRenderer? renderer;
  bool get isHost => role == 'host';
}

class PartyMessage {
  PartyMessage(this.from, this.name, this.text);
  final String from;
  final String name;
  final String text;
}

class PartyReaction {
  PartyReaction(this.emoji, this.name, this.key);
  final String emoji;
  final String name;
  final int key;
}

class PartyApi {
  PartyApi._();
  /// The reactions service takes the app token as Bearer (its URLs have no /android segment, so Http adds none).
  static Future<Map<String, dynamic>> post(String route, Map<String, dynamic> body) async {
    if (Api.reactionsBase.isEmpty) return {'status': false, 'message': 'Watch parties are not configured (REACTIONS_API)'};
    final token = await Prefs.token;
    if (token == null || token.isEmpty) return {'status': false, 'message': 'Please sign in to use watch parties'};
    final data = await Http.postJson(
      Api.reactions(route),
      body,
      headers: {...Http.jsonHeaders, 'Authorization': 'Bearer $token'},
    );
    return data is Map ? Map<String, dynamic>.from(data) : {'status': false, 'message': 'Something went wrong'};
  }
}

class PartyRoom extends ChangeNotifier {
  PartyRoom(this.code, {this.initialRole});
  final String code;
  final String? initialRole;

  static const reactionsAllowed = ['😂', '😮', '😍', '😢', '😡', '👏', '🔥', '❤️'];
  static const _seekDriftMs = 1500;
  static const _actionDriftMs = 5000;
  static const _partialSyncDriftMs = 8000;
  static const _hostBeat = Duration(minutes: 10);
  static const _iceBatch = Duration(milliseconds: 250);

  String status = 'idle'; // idle | connecting | live | ended | error
  String? error;
  late String? role = initialRole;
  String? me;
  int myUid = 0;
  Map<String, dynamic>? party;
  final Map<String, PartyPeer> peers = {};
  final List<PartyMessage> messages = [];
  final List<PartyReaction> reactions = [];
  bool camera = true;
  bool mic = false; // PRD: muted by default
  MediaStream? localStream;
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();

  io.Socket? _socket;
  List<Map<String, dynamic>> _iceServers = [];
  final Map<String, RTCPeerConnection> _pcs = {};
  final Map<String, List<Map<String, dynamic>>> _iceOut = {};
  final Map<String, Timer> _iceTimers = {};
  final Map<String, List<RTCIceCandidate>> _iceIn = {};
  Player? _player;
  final List<StreamSubscription> _playerSubs = [];
  Timer? _beat;
  bool _disposed = false;
  int _reactionKey = 0;

  bool get isHost => role == 'host';

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// Joins the relay room; call once. The player is attached separately (it may not exist yet).
  Future<void> start() async {
    status = 'connecting';
    _changed();
    await localRenderer.initialize();
    // the reactions service's own room server - not the shared relay (M-PESA, shop chat, TV remote)
    final url = Api.reactionsBase;
    _socket = io.io(url.isEmpty ? 'http://127.0.0.1:4520' : url,
        io.OptionBuilder().setTransports(['websocket']).disableAutoConnect().enableForceNew().build());
    final s = _socket!;
    s.onConnect((_) => _takeSeat());
    s.on('party-denied', (d) {
      status = 'error';
      error = d is Map ? '${d['reason']}' : 'could not join';
      _changed();
    });
    s.on('party-joined', (d) => _onJoined(Map<String, dynamic>.from(d as Map)));
    s.on('party-peer', (d) => _onPeer(Map<String, dynamic>.from(d as Map)));
    s.on('party-peer-left', (d) => _dropPeer('${(d as Map)['sid']}'));
    s.on('party-signal', (d) => _onSignal(Map<String, dynamic>.from(d as Map)));
    s.on('party-chat', (d) {
      final m = d as Map;
      messages.add(PartyMessage('${m['from']}', '${m['name']}', '${m['text']}'));
      if (messages.length > 100) messages.removeAt(0);
      _changed();
    });
    s.on('party-react', (d) {
      final r = d as Map;
      final item = PartyReaction('${r['emoji']}', '${r['name']}', _reactionKey++);
      reactions.add(item);
      if (reactions.length > 20) reactions.removeAt(0);
      _changed();
      Timer(const Duration(milliseconds: 3500), () {
        reactions.remove(item);
        _changed();
      });
    });
    s.on('party-media', (d) {
      final m = d as Map;
      final p = peers['${m['from']}'];
      if (p == null) return;
      p.camera = m['camera'] == true;
      p.mic = m['mic'] == true;
      _changed();
    });
    s.on('party-sync', (d) => _applySync(Map<String, dynamic>.from(d as Map)));
    s.on('party-sync-request', (_) => _sendState('state'));
    s.on('party-ended', (_) {
      status = 'ended';
      for (final sid in peers.keys.toList()) {
        _dropPeer(sid);
      }
      _changed();
    });
    s.connect();
  }

  Future<void> _takeSeat() async {
    final seat = await PartyApi.post('token', {
      'code': code,
      if (initialRole == 'member') 'role': 'member',
    });
    if (_disposed) return;
    if (seat['status'] != true) {
      status = 'error';
      error = '${seat['message'] ?? 'could not join the party'}';
      _changed();
      return;
    }
    _iceServers = (seat['ice'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    role = initialRole == 'member' ? 'member' : ('${seat['role']}' == 'host' ? 'host' : 'member');
    final ticket = seat['ticket'];
    if (ticket is Map && ticket['uid'] != null) {
      myUid = num.tryParse('${ticket['uid']}')?.toInt() ?? 0;
    }
    party = seat['party'] is Map ? Map<String, dynamic>.from(seat['party'] as Map) : null;
    if (localStream == null) {
      try {
        final stream = await navigator.mediaDevices.getUserMedia({
          'audio': {'echoCancellation': true, 'noiseSuppression': true},
          'video': {'facingMode': 'user', 'width': 320, 'height': 240, 'frameRate': 15},
        });
        for (final t in stream.getAudioTracks()) {
          t.enabled = false; // muted by default
        }
        if (_disposed) {
          await stream.dispose();
          return;
        }
        localStream = stream;
        localRenderer.srcObject = stream;
      } catch (e) {
        localStream = null; // permission refused / no camera: chat and watching still work
      }
    }
    _socket?.emit('party-join', [seat['ticket'], {'device': 'phone', 'media': localStream != null}]);
    _changed();
  }

  Future<void> _onJoined(Map<String, dynamic> d) async {
    me = '${d['you']}';
    role = initialRole == 'member' ? 'member' : ('${d['role']}' == 'host' ? 'host' : 'member');
    status = 'live';
    _lastSeq = 0;
    for (final sid in peers.keys.toList()) {
      _dropPeer(sid); // a reconnect starts the calls over
    }
    for (final raw in (d['peers'] as List? ?? [])) {
      final p = Map<String, dynamic>.from(raw as Map);
      final peer = await _addPeer(p);
      // Offer to every peer in the room (including own TV so it receives our camera)
      unawaited(_offerTo(peer.sid));
    }
    if (!isHost) {
      if (d['sync'] is Map) {
        unawaited(_applySync(Map<String, dynamic>.from(d['sync'] as Map)));
      }
      _socket?.emit('party-sync-request');
    }
    if (localStream != null) _socket?.emit('party-media', {'camera': camera, 'mic': mic});
    _attachHostListeners();
    _changed();
  }

  Future<void> _onPeer(Map<String, dynamic> p) async {
    await _addPeer(p);
    _changed();
  }

  Future<PartyPeer> _addPeer(Map<String, dynamic> p) async {
    final sid = '${p['sid']}';
    final existing = peers[sid];
    if (existing != null) {
      existing.name = '${p['name'] ?? existing.name}';
      existing.role = '${p['role'] ?? existing.role}';
      existing.device = '${p['device'] ?? existing.device}';
      existing.media = p['media'] != false;
      return existing;
    }
    final peer = PartyPeer(
      sid: sid,
      uid: num.tryParse('${p['uid']}')?.toInt() ?? 0,
      name: '${p['name'] ?? 'UKO viewer'}',
      role: '${p['role'] ?? 'guest'}',
      device: '${p['device'] ?? 'web'}',
      media: p['media'] != false,
    );
    peer.camera = peer.media;
    peers[sid] = peer;
    return peer;
  }

  Future<void> _dropPeer(String sid) async {
    final peer = peers.remove(sid);
    _iceTimers.remove(sid)?.cancel();
    _iceOut.remove(sid);
    _iceIn.remove(sid);
    final pc = _pcs.remove(sid);
    await pc?.close();
    final r = peer?.renderer;
    if (r != null) {
      r.srcObject = null;
      await r.dispose();
    }
    _changed();
  }

  void _signal(String to, Map<String, dynamic> data) => _socket?.emit('party-signal', {'to': to, 'data': data});

  void _queueIce(String to, RTCIceCandidate c) {
    (_iceOut[to] ??= []).add({'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex});
    _iceTimers[to] ??= Timer(_iceBatch, () {
      _iceTimers.remove(to);
      final list = _iceOut.remove(to) ?? [];
      if (list.isNotEmpty) _signal(to, {'ice': list});
    });
  }

  Future<RTCPeerConnection> _pcFor(String sid) async {
    final existing = _pcs[sid];
    if (existing != null) return existing;
    final pc = await createPeerConnection({'iceServers': _iceServers, 'sdpSemantics': 'unified-plan'});
    _pcs[sid] = pc;
    final stream = localStream;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }
    } else {
      for (final kind in [RTCRtpMediaType.RTCRtpMediaTypeVideo, RTCRtpMediaType.RTCRtpMediaTypeAudio]) {
        await pc.addTransceiver(kind: kind, init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly));
      }
    }
    pc.onIceCandidate = (c) {
      if (c.candidate != null) _queueIce(sid, c);
    };
    pc.onTrack = (event) async {
      if (event.streams.isEmpty) return;
      final peer = peers[sid];
      if (peer == null) return;
      if (peer.renderer == null) {
        final r = RTCVideoRenderer();
        await r.initialize();
        peer.renderer = r;
      }
      peer.renderer!.srcObject = event.streams.first;
      _changed();
    };
    return pc;
  }

  Future<void> _offerTo(String sid) async {
    try {
      final pc = await _pcFor(sid);
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      _signal(sid, {'sdp': {'type': offer.type, 'sdp': offer.sdp}});
    } catch (e) {
      debugPrint('party offer: $e');
    }
  }

  Future<void> _onSignal(Map<String, dynamic> msg) async {
    final from = '${msg['from']}';
    final data = msg['data'] is Map ? Map<String, dynamic>.from(msg['data'] as Map) : const <String, dynamic>{};
    try {
      final pc = await _pcFor(from);
      final sdp = data['sdp'];
      if (sdp is Map) {
        await pc.setRemoteDescription(RTCSessionDescription('${sdp['sdp']}', '${sdp['type']}'));
        for (final c in _iceIn.remove(from) ?? const <RTCIceCandidate>[]) {
          await pc.addCandidate(c);
        }
        if (sdp['type'] == 'offer') {
          final answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          _signal(from, {'sdp': {'type': answer.type, 'sdp': answer.sdp}});
        }
      }
      final ice = data['ice'];
      if (ice is List) {
        final candidates = ice.whereType<Map>().map((c) =>
            RTCIceCandidate('${c['candidate']}', c['sdpMid'] as String?, (c['sdpMLineIndex'] as num?)?.toInt()));
        if (await pc.getRemoteDescription() == null) {
          (_iceIn[from] ??= []).addAll(candidates);
        } else {
          for (final c in candidates) {
            await pc.addCandidate(c);
          }
        }
      }
    } catch (e) {
      debugPrint('party signal: $e');
    }
  }

  // ---- playback: the host's player drives, everyone else follows

  /// The screen's media_kit player; attach as soon as it exists.
  void attachPlayer(Player player) {
    _player = player;
    _attachHostListeners();
  }

  void _attachHostListeners() {
    for (final s in _playerSubs) {
      s.cancel();
    }
    _playerSubs.clear();
    _beat?.cancel();
    _seekDebounce?.cancel();
    final p = _player;
    if (p == null || status != 'live') return;
    if (!isHost) return _attachGuestLock(p);
    _playerSubs.add(p.stream.playing.listen((playing) => _sendState(playing ? 'play' : 'pause', playing: playing)));
    _playerSubs.add(p.stream.rate.listen((_) => _sendState('rate')));
    // a seek shows up as a position jump the clock can't explain
    Duration last = p.state.position;
    DateTime lastAt = DateTime.now();
    _playerSubs.add(p.stream.position.listen((pos) {
      final now = DateTime.now();
      final elapsedMs = p.state.playing ? (now.difference(lastAt).inMilliseconds * p.state.rate).round() : 0;
      final expected = last + Duration(milliseconds: elapsedMs);
      if ((pos - expected).inMilliseconds.abs() > 2500) _scheduleSeek(pos);
      last = pos;
      lastAt = now;
    }));
    _sendState('state');
    _beat = Timer.periodic(_hostBeat, (_) => _sendState('state'));
  }

  /// Members: transport controls are removed on the player screen; sync ONCE when media duration is ready,
  /// then let playback + audio run smoothly (only adjusting on explicit host play/pause/seek or the 10-min beat).
  void _attachGuestLock(Player p) {
    _playerSubs.add(p.stream.duration.listen((d) {
      if (d <= Duration.zero || _initialSynced) return;
      _syncGuestPlayer(p, action: 'state');
    }));
    if (p.state.duration > Duration.zero && !_initialSynced) {
      _syncGuestPlayer(p, action: 'state');
    }
  }

  ({Duration position, Duration duration, bool playing, double rate, DateTime at})? _hostState;
  int _lastSeq = 0;
  bool _initialSynced = false;
  Timer? _seekDebounce;
  String _lastEmitAction = '';
  DateTime _lastEmitAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastEmitPosMs = -1;

  bool? get hostPlaying => _hostState?.playing;
  Duration get hostDuration => _hostState?.duration ?? Duration.zero;
  Duration? get hostPositionNow => _hostNow()?.position;

  ({Duration position, Duration duration, bool playing, double rate})? _hostNow() {
    final s = _hostState;
    if (s == null) return null;
    final elapsedMs = s.playing ? (DateTime.now().difference(s.at).inMilliseconds * s.rate).round() : 0;
    var pos = s.position + Duration(milliseconds: elapsedMs < 0 ? 0 : elapsedMs);
    if (s.duration > Duration.zero && pos > s.duration) pos = s.duration;
    return (position: pos, duration: s.duration, playing: s.playing, rate: s.rate);
  }

  Future<void> _syncGuestPlayer(Player p, {String action = 'state'}) async {
    if (isHost) return;
    final h = _hostNow();
    if (h == null) return;
    if (p.state.duration <= Duration.zero) return;
    final firstSync = !_initialSynced;
    _initialSynced = true;
    if ((p.state.rate - h.rate).abs() > 0.01) {
      await p.setRate(h.rate);
    }
    final diffMs = (p.state.position - h.position).inMilliseconds.abs();
    if (firstSync) {
      if (diffMs > 750) await p.seek(h.position);
    } else if (action == 'seek') {
      if (diffMs > _seekDriftMs) await p.seek(h.position);
    } else if (action == 'play' || action == 'pause') {
      if (diffMs > _actionDriftMs) await p.seek(h.position);
    } else {
      if (diffMs > _partialSyncDriftMs) await p.seek(h.position);
    }
    if (h.playing && !p.state.playing) await p.play();
    if (!h.playing && p.state.playing) await p.pause();
  }

  void _scheduleSeek([Duration? position]) {
    if (!isHost) return;
    _seekDebounce?.cancel();
    _seekDebounce = Timer(const Duration(milliseconds: 200), () {
      _seekDebounce = null;
      _sendState('seek', position: position);
    });
  }

  void syncNow([String action = 'seek', Duration? position, bool? playing]) {
    if (action == 'seek') {
      _scheduleSeek(position);
    } else {
      _sendState(action, position: position, playing: playing);
    }
  }

  void _sendState(String action, {Duration? position, bool? playing}) {
    final p = _player;
    if (p == null || !isHost) return;
    final pos = position ?? p.state.position;
    final now = DateTime.now();
    if (action != 'state' &&
        _lastEmitAction == action &&
        now.difference(_lastEmitAt).inMilliseconds < 150 &&
        (pos.inMilliseconds - _lastEmitPosMs).abs() < 500) {
      return;
    }
    _lastEmitAction = action;
    _lastEmitAt = now;
    _lastEmitPosMs = pos.inMilliseconds;
    final dur = p.state.duration;
    final rate = p.state.rate >= 0.25 && p.state.rate <= 4.0 ? p.state.rate : 1.0;
    _socket?.emit('party-sync', {
      'action': action,
      'position': pos.inMilliseconds / 1000.0,
      'duration': dur > Duration.zero ? dur.inMilliseconds / 1000.0 : 0.0,
      'playing': playing ?? p.state.playing,
      'rate': rate,
    });
  }

  Future<void> _applySync(Map<String, dynamic> s) async {
    if (isHost) return;
    final seq = (s['seq'] as num?)?.toInt() ?? 0;
    if (seq > 0 && seq < _lastSeq) return;
    if (seq > 0) _lastSeq = seq;
    final rawPos = ((s['position'] as num?) ?? 0).toDouble();
    final target = Duration(milliseconds: (rawPos < 0 ? 0 : rawPos * 1000).round());
    final rawDur = ((s['duration'] as num?) ?? 0).toDouble();
    final duration = rawDur > 0
        ? Duration(milliseconds: (rawDur * 1000).round())
        : (_hostState?.duration ?? Duration.zero);
    final rawRate = (s['rate'] as num?)?.toDouble();
    final rate = rawRate != null && rawRate >= 0.25 && rawRate <= 4.0 ? rawRate : (_hostState?.rate ?? 1.0);
    _hostState = (position: target, duration: duration, playing: s['playing'] == true, rate: rate, at: DateTime.now());
    _changed();
    final p = _player;
    if (p == null) return;
    await _syncGuestPlayer(p, action: '${s['action'] ?? 'state'}');
  }

  // ---- controls

  void toggleMic() {
    final stream = localStream;
    if (stream == null) return;
    mic = !mic;
    for (final t in stream.getAudioTracks()) {
      t.enabled = mic;
    }
    _socket?.emit('party-media', {'camera': camera, 'mic': mic});
    _changed();
  }

  void toggleCamera() {
    final stream = localStream;
    if (stream == null) return;
    camera = !camera;
    for (final t in stream.getVideoTracks()) {
      t.enabled = camera;
    }
    _socket?.emit('party-media', {'camera': camera, 'mic': mic});
    _changed();
  }

  void sendChat(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    _socket?.emit('party-chat', clean.length > 300 ? clean.substring(0, 300) : clean);
  }

  void react(String emoji) => _socket?.emit('party-react', emoji);

  Future<void> end() async {
    if (!isHost) return;
    await PartyApi.post('end', {'code': code});
    _socket?.emit('party-end');
    status = 'ended';
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _playerSubs) {
      s.cancel();
    }
    _beat?.cancel();
    _seekDebounce?.cancel();
    for (final t in _iceTimers.values) {
      t.cancel();
    }
    final s = _socket;
    if (s != null) {
      s.emit('party-leave');
      s.clearListeners();
      s.dispose();
    }
    for (final pc in _pcs.values) {
      pc.close();
    }
    for (final p in peers.values) {
      p.renderer?.srcObject = null;
      p.renderer?.dispose();
    }
    localRenderer.srcObject = null;
    localRenderer.dispose();
    localStream?.getTracks().forEach((t) => t.stop());
    localStream?.dispose();
    super.dispose();
  }
}
