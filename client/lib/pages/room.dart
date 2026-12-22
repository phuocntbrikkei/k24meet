import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart';

import '../api.dart';
import '../theme.dart';

class RoundControl extends StatelessWidget {
  const RoundControl(
      {super.key, required this.icon, required this.label, required this.onTap, this.alert = false, this.active = false, this.badge = 0});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool alert, active;
  final int badge;

  @override
  Widget build(BuildContext context) => Badge(
        isLabelVisible: badge > 0,
        label: Text('$badge'),
        child: IconButton(
          tooltip: label,
          onPressed: onTap,
          icon: Icon(icon, size: 22),
          style: IconButton.styleFrom(
            fixedSize: const Size(48, 48),
            backgroundColor: alert ? danger : (active ? const Color(0xFF7FD6CB) : const Color(0xFF353C43)),
            foregroundColor: active ? Colors.black : Colors.white,
            disabledBackgroundColor: const Color(0xFF353C43),
          ),
        ),
      );
}

class _ChatMessage {
  _ChatMessage(this.name, this.text, this.mine) : at = DateTime.now();
  final String name, text;
  final bool mine;
  final DateTime at;
}

class _Reaction {
  _Reaction(this.emoji, this.name);
  final String emoji, name;
}

enum _Panel { none, chat, people }

const _emojis = ['👍', '❤️', '😂', '👏', '🎉', '😮'];

class RoomPage extends StatefulWidget {
  const RoomPage({super.key, required this.admission, required this.mic, required this.camera, required this.onLeft});
  final Admission admission;
  final bool mic, camera;
  final void Function(String reason) onLeft;
  @override
  State<RoomPage> createState() => _RoomPageState();
}

class _RoomPageState extends State<RoomPage> {
  final _room = Room(roomOptions: const RoomOptions(adaptiveStream: true, dynacast: true));
  late final EventsListener<RoomEvent> _events = _room.createListener();
  final _chat = <_ChatMessage>[];
  final _chatInput = TextEditingController();
  final _chatFocus = FocusNode();
  final _reactions = <_Reaction>[];
  List<Knock> _knocks = [];
  Timer? _knockTimer;
  _Panel _panel = _Panel.none;
  int _unread = 0;
  bool _connected = false, _reconnecting = false, _left = false;
  final _pending = <String>{};

  Meeting get _meeting => widget.admission.meeting;
  bool get _isHost => widget.admission.isHost;
  LocalParticipant? get _me => _room.localParticipant;
  // Chia sẻ màn hình trên điện thoại cần dịch vụ nền riêng, chưa hỗ trợ ở bản này.
  bool get _canShare => defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    _room.addListener(_refresh);
    _events
      ..on<RoomReconnectingEvent>((_) => _set(() => _reconnecting = true))
      ..on<RoomReconnectedEvent>((_) => _set(() => _reconnecting = false))
      ..on<RoomDisconnectedEvent>((e) => _finish(switch (e.reason) {
            DisconnectReason.participantRemoved => 'Chủ phòng đã mời bạn ra khỏi cuộc họp',
            DisconnectReason.roomDeleted => 'Chủ phòng đã kết thúc cuộc họp',
            _ => 'Bạn đã mất kết nối với cuộc họp',
          }))
      ..on<ParticipantConnectedEvent>((e) => _notify('${e.participant.name} đã tham gia'))
      ..on<ParticipantDisconnectedEvent>((e) => _notify('${e.participant.name} đã rời đi'))
      ..on<ParticipantAttributesChanged>((e) {
        if (e.participant != _me && e.attributes['hand'] == '1') _notify('${e.participant.name} giơ tay');
        _refresh();
      })
      ..on<DataReceivedEvent>(_onData);
    _connect();
  }

  void _refresh() => _set(() {});
  void _set(VoidCallback f) => mounted ? setState(f) : null;
  void _notify(String s) => mounted && _connected ? toast(context, s) : null;

  Future<void> _connect() async {
    try {
      await _room.connect(widget.admission.url, widget.admission.token);
    } catch (e) {
      debugPrint('connect failed: $e');
      return _finish('Không kết nối được vào phòng họp. Hãy kiểm tra mạng và thử lại');
    }
    if (_left || !mounted) return;
    setState(() => _connected = true);
    if (widget.mic) await _device('mic', () => _me!.setMicrophoneEnabled(true));
    if (widget.camera) await _device('camera', () => _me!.setCameraEnabled(true));
    if (_isHost) unawaited(_pollKnocks());
  }

  Future<void> _finish(String reason) async {
    if (_left) return;
    _left = true;
    _knockTimer?.cancel();
    if (mounted) widget.onLeft(reason);
  }

  Future<void> _leave() async {
    final done = _finish('Bạn đã rời cuộc họp');
    await _room.disconnect();
    await done;
  }

  Future<void> _endForAll() async {
    try {
      await api.call('POST', '/meetings/${_meeting.code}/end');
      await _finish('Bạn đã kết thúc cuộc họp');
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  @override
  void dispose() {
    _left = true;
    _knockTimer?.cancel();
    _room.removeListener(_refresh);
    _chatInput.dispose();
    _chatFocus.dispose();
    unawaited(() async {
      await _events.dispose();
      await _room.disconnect();
      await _room.dispose();
    }());
    super.dispose();
  }

  Future<void> _device(String key, Future<Object?> Function() action) async {
    if (!_pending.add(key)) return;
    _refresh();
    try {
      await action();
    } catch (e) {
      debugPrint('$key failed: $e');
      // Người dùng bấm Hủy ở hộp chọn màn hình cũng rơi vào đây, không cần báo lỗi.
      if (mounted && key != 'screen') {
        toast(context, key == 'mic' ? 'Không mở được micro. Hãy kiểm tra quyền truy cập' : 'Không mở được camera. Hãy kiểm tra quyền truy cập');
      }
    }
    _pending.remove(key);
    _refresh();
  }

  Future<void> _toggleShare() => _device('screen', () async {
        final me = _me!;
        if (me.isScreenShareEnabled()) return me.setScreenShareEnabled(false);
        if (kIsWeb) return me.setScreenShareEnabled(true, captureScreenAudio: true);
        final source = await showDialog<dynamic>(
            context: context,
            builder: (_) => ScreenSelectDialog(
                titleText: 'Chọn nội dung chia sẻ', screenTabText: 'Toàn màn hình', windowTabText: 'Cửa sổ', cancelText: 'Hủy', shareText: 'Chia sẻ'));
        if (source == null) return null;
        return me.setScreenShareEnabled(true,
            screenShareCaptureOptions: ScreenShareCaptureOptions(sourceId: source.id, maxFrameRate: 15));
      });

  bool _handUp(Participant p) => p.attributes['hand'] == '1';

  Future<void> _send(String topic, String text) async {
    try {
      await _me!.publishData(utf8.encode(text), reliable: true, topic: topic);
    } catch (e) {
      if (mounted) toast(context, 'Không gửi được, hãy thử lại');
      rethrow;
    }
  }

  void _onData(DataReceivedEvent e) {
    final p = e.participant;
    if (p == null) return;
    final text = utf8.decode(e.data, allowMalformed: true);
    if (e.topic == 'chat') {
      _set(() {
        _chat.add(_ChatMessage(p.name, text, false));
        if (_panel != _Panel.chat) _unread++;
      });
    } else if (e.topic == 'reaction' && _emojis.contains(text)) {
      _showReaction(text, p.name);
    }
  }

  Future<void> _sendChat() async {
    final text = _chatInput.text.trim();
    if (text.isEmpty) return;
    _chatInput.clear();
    _chatFocus.requestFocus();
    try {
      await _send('chat', text);
      _set(() => _chat.add(_ChatMessage('Bạn', text, true)));
    } catch (_) {
      if (mounted && _chatInput.text.isEmpty) _chatInput.text = text;
    }
  }

  void _showReaction(String emoji, String name) {
    final r = _Reaction(emoji, name);
    _set(() => _reactions.add(r));
    Timer(const Duration(seconds: 4), () => _set(() => _reactions.remove(r)));
  }

  Future<void> _pollKnocks() async {
    if (_left) return;
    try {
      final k = await api.knocks(_meeting.code);
      _set(() => _knocks = k);
    } on ApiException catch (e) {
      debugPrint('knocks: ${e.message}');
    }
    if (!_left) _knockTimer = Timer(const Duration(seconds: 3), _pollKnocks);
  }

  Future<void> _decide(List<Knock> list, bool approve) async {
    _set(() => _knocks = _knocks.where((k) => !list.contains(k)).toList());
    await _hostCall([for (final k in list) '/knocks/${k.id}'], {'approve': approve});
  }

  Future<void> _hostCall(List<String> paths, [Map<String, dynamic>? body]) async {
    try {
      await Future.wait([for (final p in paths) api.call('POST', '/meetings/${_meeting.code}$p', body)]);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _meeting.link));
    if (mounted) toast(context, 'Đã sao chép link cuộc họp');
  }

  void _toggle(_Panel p) => setState(() {
        _panel = _panel == p ? _Panel.none : p;
        if (_panel == _Panel.chat) _unread = 0;
      });

  // ---------- Giao diện ----------

  List<Participant> get _everyone => [?_me, ..._room.remoteParticipants.values];

  TrackPublication? _screenOf(Participant p) {
    for (final t in p.videoTrackPublications) {
      if (t.isScreenShare && t.track != null && !t.muted) return t;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 900;
    if (!_connected) {
      return const Scaffold(
          body: Center(child: Column(mainAxisSize: MainAxisSize.min, spacing: 20, children: [CircularProgressIndicator(), Text('Đang vào phòng họp…')])));
    }
    final panel = _panel == _Panel.none ? null : _panelView();
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          if (_reconnecting)
            Container(
                width: double.infinity,
                color: const Color(0xFF8A5A00),
                padding: const EdgeInsets.all(8),
                child: const Text('Mất kết nối, đang thử kết nối lại…', textAlign: TextAlign.center)),
          if (!_room.canPlaybackAudio)
            MaterialBanner(content: const Text('Trình duyệt đang chặn âm thanh'), actions: [
              TextButton(onPressed: _room.startAudio, child: const Text('Bật âm thanh')),
            ]),
          if (_knocks.isNotEmpty) _knockBar(),
          Expanded(
            child: Row(children: [
              Expanded(
                child: !wide && panel != null
                    ? panel
                    : Stack(children: [
                        Padding(padding: const EdgeInsets.all(12), child: _stage(wide)),
                        Positioned(
                          left: 24,
                          bottom: 20,
                          child: IgnorePointer(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 6, children: [
                              for (final r in _reactions)
                                DecoratedBox(
                                    decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(20)),
                                    child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                        child: Text('${r.emoji}  ${r.name}', style: const TextStyle(fontSize: 18)))),
                            ]),
                          ),
                        ),
                      ]),
              ),
              if (wide && panel != null)
                Padding(padding: const EdgeInsets.fromLTRB(0, 12, 12, 12), child: SizedBox(width: 340, child: panel)),
            ]),
          ),
          _controls(wide),
        ]),
      ),
    );
  }

  Widget _knockBar() => Material(
        color: const Color(0xFF17443F),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(children: [
            const Icon(Icons.person_add_alt_1, size: 20),
            const SizedBox(width: 12),
            Expanded(
                child: Text(
                    _knocks.length == 1
                        ? '${_knocks.first.name}${_knocks.first.signedIn ? '' : ' (khách)'} muốn tham gia'
                        : '${_knocks.length} người muốn tham gia: ${_knocks.map((k) => k.name).join(', ')}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis)),
            TextButton(
                onPressed: () => _decide(_knocks, false), child: Text(_knocks.length == 1 ? 'Từ chối' : 'Từ chối tất cả')),
            const SizedBox(width: 4),
            FilledButton(
                onPressed: () => _decide(_knocks, true), child: Text(_knocks.length == 1 ? 'Cho vào' : 'Cho tất cả vào')),
          ]),
        ),
      );

  Widget _stage(bool wide) {
    final all = _everyone;
    // Ưu tiên màn hình của người khác hơn màn hình chính mình.
    final sharer = [...all.skip(1), ...all.take(1)].where((p) => _screenOf(p) != null).firstOrNull;
    if (sharer != null) {
      final track = _screenOf(sharer)!.track as VideoTrack;
      final main = Column(children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ColoredBox(color: Colors.black, child: SizedBox.expand(child: VideoTrackRenderer(track, key: ValueKey(track.sid)))),
          ),
        ),
        const SizedBox(height: 8),
        Text(sharer == _me ? 'Bạn đang chia sẻ màn hình' : '${sharer.name} đang chia sẻ màn hình', style: const TextStyle(color: Colors.white70)),
      ]);
      final strip = ListView.separated(
        scrollDirection: wide ? Axis.vertical : Axis.horizontal,
        itemCount: all.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8, height: 8),
        itemBuilder: (_, i) => AspectRatio(aspectRatio: 16 / 9, child: _tile(all[i])),
      );
      return wide
          ? Row(children: [Expanded(child: main), const SizedBox(width: 12), SizedBox(width: 220, child: strip)])
          : Column(children: [Expanded(child: main), const SizedBox(height: 8), SizedBox(height: 100, child: strip)]);
    }

    final limit = wide ? 16 : 8;
    var shown = all;
    if (all.length > limit) {
      // Khi quá đông: luôn giữ mình, còn lại ưu tiên người vừa nói và người bật camera.
      final others = all.skip(1).toList();
      int score(Participant p) => (p.lastSpokeAt?.millisecondsSinceEpoch ?? 0) + (p.isCameraEnabled() ? 1 : 0);
      others.sort((a, b) => score(b).compareTo(score(a)));
      shown = [all.first, ...others.take(limit - 1)];
    }
    return LayoutBuilder(builder: (context, c) {
      const gap = 10.0;
      final n = shown.length;
      // Chọn số cột cho ô 16:9 lớn nhất.
      var cols = 1;
      var best = 0.0;
      for (var k = 1; k <= n; k++) {
        final rows = (n / k).ceil();
        final w = min((c.maxWidth - gap * (k - 1)) / k, (c.maxHeight - gap * (rows - 1)) / rows * 16 / 9);
        if (w > best) (best, cols) = (w, k);
      }
      final rows = (n / cols).ceil();
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      final h = (c.maxHeight - gap * (rows - 1)) / rows;
      final tileW = min(w, h * 16 / 9), tileH = min(h, w * (wide ? 9 / 16 : 1.1));
      return Stack(children: [
        Center(
          child: Wrap(alignment: WrapAlignment.center, spacing: gap, runSpacing: gap, children: [
            for (final p in shown) SizedBox(key: ValueKey(p.sid), width: tileW.floorToDouble(), height: tileH.floorToDouble(), child: _tile(p)),
          ]),
        ),
        if (all.length > n)
          Positioned(right: 0, top: 0, child: Chip(label: Text('+${all.length - n} người khác'))),
      ]);
    });
  }

  bool _isHostParticipant(Participant p) => p.identity.startsWith('u${_meeting.hostId}-');

  Widget _tile(Participant p) {
    TrackPublication? cam;
    for (final t in p.videoTrackPublications) {
      if (t.source == TrackSource.camera && t.track != null && !t.muted) cam = t;
    }
    final color = HSLColor.fromAHSL(1, (p.identity.hashCode % 360).toDouble(), .35, .38).toColor();
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      decoration: BoxDecoration(
        color: roomSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(width: 3, color: p.isSpeaking ? const Color(0xFF7FD6CB) : Colors.transparent),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Stack(fit: StackFit.expand, children: [
          if (cam != null)
            VideoTrackRenderer(cam.track as VideoTrack, key: ValueKey(cam.sid), fit: VideoViewFit.cover)
          else
            Center(
              child: LayoutBuilder(
                builder: (_, c) => CircleAvatar(
                    radius: (c.biggest.shortestSide * .22).clamp(16, 60),
                    backgroundColor: color,
                    child: Text(p.name.isEmpty ? '?' : p.name.characters.first.toUpperCase(),
                        style: TextStyle(color: Colors.white, fontSize: (c.biggest.shortestSide * .18).clamp(14, 48)))),
              ),
            ),
          Positioned(
            left: 8,
            bottom: 8,
            right: 8,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [
                    if (!p.isMicrophoneEnabled()) const Icon(Icons.mic_off, size: 15, color: Color(0xFFFF9A92)),
                    Flexible(
                        child: Text(p == _me ? '${p.name} (Bạn)' : p.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13))),
                  ]),
                ),
              ),
            ),
          ),
          if (_handUp(p)) const Positioned(right: 10, top: 10, child: Icon(Icons.back_hand, color: Color(0xFFFFC94D), size: 26)),
        ]),
      ),
    );
  }

  Widget _controls(bool wide) {
    final me = _me!;
    final mic = me.isMicrophoneEnabled(), cam = me.isCameraEnabled(), share = me.isScreenShareEnabled(), hand = _handUp(me);
    final buttons = [
      RoundControl(
          icon: mic ? Icons.mic : Icons.mic_off,
          label: mic ? 'Tắt micro' : 'Bật micro',
          alert: !mic,
          onTap: _pending.contains('mic') ? null : () => _device('mic', () => me.setMicrophoneEnabled(!mic))),
      RoundControl(
          icon: cam ? Icons.videocam : Icons.videocam_off,
          label: cam ? 'Tắt camera' : 'Bật camera',
          alert: !cam,
          onTap: _pending.contains('camera') ? null : () => _device('camera', () => me.setCameraEnabled(!cam))),
      if (_canShare)
        RoundControl(
            icon: share ? Icons.stop_screen_share : Icons.present_to_all,
            label: share ? 'Dừng chia sẻ' : 'Chia sẻ màn hình',
            active: share,
            onTap: _pending.contains('screen') ? null : _toggleShare),
      MenuAnchor(
        builder: (_, c, _) => RoundControl(
            icon: Icons.emoji_emotions_outlined, label: 'Thả biểu cảm', onTap: () => c.isOpen ? c.close() : c.open()),
        menuChildren: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            for (final e in _emojis)
              IconButton(
                  tooltip: e,
                  onPressed: () {
                    _send('reaction', e).then((_) => _showReaction(e, 'Bạn'), onError: (_) {});
                  },
                  icon: Text(e, style: const TextStyle(fontSize: 22))),
          ]),
        ],
      ),
      RoundControl(
          icon: Icons.back_hand_outlined,
          label: hand ? 'Hạ tay' : 'Giơ tay',
          active: hand,
          onTap: _pending.contains('hand')
              ? null
              : () => _device('hand', () => me.setAttributes({...me.attributes, 'hand': hand ? '' : '1'}))),
      if (!wide) ..._panelButtons(),
      if (_isHost)
        MenuAnchor(
          builder: (_, c, _) => _leaveButton(() => c.isOpen ? c.close() : c.open()),
          menuChildren: [
            MenuItemButton(onPressed: _leave, child: const Text('Rời cuộc họp')),
            MenuItemButton(onPressed: _endForAll, child: const Text('Kết thúc cho tất cả', style: TextStyle(color: Color(0xFFFF9A92)))),
          ],
        )
      else
        _leaveButton(_leave),
    ];
    final bar = Wrap(alignment: WrapAlignment.center, spacing: wide ? 12 : 8, runSpacing: 8, children: buttons);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      child: wide
          ? Row(children: [
              Expanded(
                child: Row(children: [
                  Flexible(child: Text(_meeting.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                  IconButton(tooltip: 'Sao chép link', onPressed: _copyLink, icon: const Icon(Icons.link)),
                ]),
              ),
              bar,
              Expanded(child: Row(mainAxisAlignment: MainAxisAlignment.end, spacing: 12, children: _panelButtons())),
            ])
          : bar,
    );
  }

  Widget _leaveButton(VoidCallback onTap) => IconButton(
        tooltip: 'Rời đi',
        onPressed: onTap,
        icon: const Icon(Icons.call_end),
        style: IconButton.styleFrom(backgroundColor: danger, foregroundColor: Colors.white, fixedSize: const Size(64, 48)),
      );

  List<Widget> _panelButtons() => [
        RoundControl(
            icon: Icons.settings_outlined,
            label: 'Thiết bị',
            onTap: () => showDialog<void>(context: context, builder: (_) => Theme(data: darkTheme, child: _DeviceDialog(room: _room)))),
        RoundControl(
            icon: Icons.people_outline, label: 'Mọi người (${_everyone.length})', active: _panel == _Panel.people, onTap: () => _toggle(_Panel.people)),
        RoundControl(
            icon: Icons.chat_bubble_outline, label: 'Trò chuyện', badge: _unread, active: _panel == _Panel.chat, onTap: () => _toggle(_Panel.chat)),
      ];

  Widget _panelView() => Material(
        color: roomSurface,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 8, 6),
            child: Row(children: [
              Expanded(
                  child: Text(_panel == _Panel.chat ? 'Trò chuyện' : 'Mọi người (${_everyone.length})',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
              IconButton(tooltip: 'Đóng', onPressed: () => _toggle(_panel), icon: const Icon(Icons.close)),
            ]),
          ),
          Expanded(child: _panel == _Panel.chat ? _chatView() : _peopleView()),
        ]),
      );

  Widget _chatView() => Column(children: [
        Expanded(
          child: _chat.isEmpty
              ? const Center(
                  child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('Tin nhắn chỉ hiển thị cho người đang trong phòng và mất khi cuộc họp kết thúc.',
                          textAlign: TextAlign.center, style: TextStyle(color: Colors.white60, height: 1.5))))
              : SelectionArea(child: ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  itemCount: _chat.length,
                  itemBuilder: (_, i) {
                    final m = _chat[_chat.length - 1 - i];
                    final time = '${m.at.hour.toString().padLeft(2, '0')}:${m.at.minute.toString().padLeft(2, '0')}';
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${m.name}  $time', style: TextStyle(fontSize: 12, color: m.mine ? const Color(0xFF7FD6CB) : Colors.white60)),
                        const SizedBox(height: 2),
                        Text(m.text, style: const TextStyle(height: 1.4)),
                      ]),
                    );
                  })),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: _chatInput,
            focusNode: _chatFocus,
            maxLength: 2000,
            onSubmitted: (_) => _sendChat(),
            decoration: InputDecoration(
                hintText: 'Nhắn cho mọi người',
                counterText: '',
                suffixIcon: IconButton(tooltip: 'Gửi', onPressed: _sendChat, icon: const Icon(Icons.send))),
          ),
        ),
      ]);

  Widget _peopleView() => ListView(children: [
        ListTile(leading: const Icon(Icons.link), title: const Text('Sao chép link mời'), subtitle: Text(_meeting.code), onTap: _copyLink),
        const Divider(height: 1),
        for (final p in _everyone)
          ListTile(
            title: Text(p == _me ? '${p.name} (Bạn)' : p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: _isHostParticipant(p) ? const Text('Chủ phòng') : null,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (_handUp(p)) const Icon(Icons.back_hand, size: 18, color: Color(0xFFFFC94D)),
              const SizedBox(width: 8),
              Icon(p.isMicrophoneEnabled() ? Icons.mic : Icons.mic_off, size: 18),
              if (_isHost && p != _me)
                PopupMenuButton<String>(
                  tooltip: 'Quản lý ${p.name}',
                  onSelected: (a) => _hostCall(['/participants/${Uri.encodeComponent(p.identity)}/$a']),
                  itemBuilder: (_) => [
                    if (p.isMicrophoneEnabled()) const PopupMenuItem(value: 'mute', child: Text('Tắt micro')),
                    const PopupMenuItem(value: 'remove', child: Text('Mời ra khỏi phòng')),
                  ],
                ),
            ]),
          ),
      ]);
}

class _DeviceDialog extends StatefulWidget {
  const _DeviceDialog({required this.room});
  final Room room;
  @override
  State<_DeviceDialog> createState() => _DeviceDialogState();
}

class _DeviceDialogState extends State<_DeviceDialog> {
  List<MediaDevice>? _devices;

  @override
  void initState() {
    super.initState();
    Hardware.instance.enumerateDevices().then((d) => mounted ? setState(() => _devices = d) : null);
  }

  Widget _picker(String label, String kind, String? selected, Future<void> Function(MediaDevice) apply) {
    final list = [for (final d in _devices!) if (d.kind == kind && d.deviceId.isNotEmpty) d];
    if (list.isEmpty) return const SizedBox.shrink();
    return DropdownButtonFormField<String>(
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      initialValue: list.any((d) => d.deviceId == selected) ? selected : null,
      items: [
        for (final (i, d) in list.indexed)
          DropdownMenuItem(value: d.deviceId, child: Text(d.label.isEmpty ? '$label ${i + 1}' : d.label, overflow: TextOverflow.ellipsis)),
      ],
      onChanged: (id) async {
        try {
          await apply(list.firstWhere((d) => d.deviceId == id));
        } catch (_) {
          if (mounted) toast(context, 'Không chuyển được sang thiết bị này');
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Thiết bị'),
        content: SizedBox(
          width: 380,
          child: _devices == null
              ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
              : Column(mainAxisSize: MainAxisSize.min, spacing: 18, children: [
                  const SizedBox.shrink(),
                  _picker('Micro', 'audioinput', widget.room.selectedAudioInputDeviceId, widget.room.setAudioInputDevice),
                  _picker('Camera', 'videoinput', widget.room.selectedVideoInputDeviceId, widget.room.setVideoInputDevice),
                  _picker('Loa', 'audiooutput', widget.room.selectedAudioOutputDeviceId, widget.room.setAudioOutputDevice),
                ]),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Xong'))],
      );
}
