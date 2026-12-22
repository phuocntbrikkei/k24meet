import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:livekit_client/livekit_client.dart' hide Participant;

import '../api.dart';
import '../theme.dart';
import '../widgets/auth_dialog.dart';
import 'room.dart';

/// Một link họp: sảnh chờ → (chờ duyệt) → phòng họp → màn hình đã rời.
class MeetingPage extends StatefulWidget {
  const MeetingPage({super.key, required this.code});
  final String code;
  @override
  State<MeetingPage> createState() => _MeetingPageState();
}

class _MeetingPageState extends State<MeetingPage> {
  final _name = TextEditingController(text: api.guestName);
  Meeting? _meeting;
  Admission? _admission;
  String? _error, _ended, _knockId;
  bool _busy = false, _mic = true, _camera = true;
  LocalVideoTrack? _preview;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    api.addListener(_refresh);
    _load();
  }

  void _refresh() => mounted ? setState(() {}) : null;

  Future<void> _load() async {
    try {
      final m = await api.meeting(widget.code);
      if (!mounted) return;
      setState(() => _meeting = m);
      if (_camera) unawaited(_startPreview());
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _startPreview() async {
    try {
      final t = await LocalVideoTrack.createCameraTrack();
      // Người dùng có thể đã tắt camera hoặc vào phòng trong lúc trình duyệt hỏi quyền.
      if (!mounted || !_camera || _admission != null || _preview != null) {
        await t.stop();
        await t.dispose();
        return;
      }
      setState(() => _preview = t);
    } catch (_) {
      if (mounted) {
        setState(() => _camera = false);
        toast(context, 'Không mở được camera. Hãy kiểm tra quyền truy cập, bạn vẫn có thể vào họp');
      }
    }
  }

  Future<void> _stopPreview() async {
    final t = _preview;
    _preview = null;
    await t?.stop();
    await t?.dispose();
  }

  Future<void> _toggleCamera() async {
    setState(() => _camera = !_camera);
    if (_camera) {
      await _startPreview();
    } else {
      await _stopPreview();
      _refresh();
    }
  }

  Future<void> _join() async {
    if (_busy) return;
    final name = _name.text.trim();
    if (api.user == null && name.isEmpty) return toast(context, 'Hãy nhập tên của bạn');
    setState(() => _busy = true);
    try {
      if (api.user == null) await api.saveGuestName(name);
      await _handle(await api.call('POST', '/meetings/${widget.code}/join', {'name': name}));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _handle(dynamic r) async {
    if (r['status'] == 'admitted') {
      _knockId = null;
      await _stopPreview();
      if (mounted) setState(() { _admission = Admission.fromJson(r); _ended = null; });
    } else if (r['status'] == 'pending') {
      _knockId ??= r['knockId'];
      _poll = Timer(const Duration(seconds: 2), _checkKnock);
    } else {
      _knockId = null;
      await _stopPreview();
      if (mounted) setState(() => _ended = 'Chủ phòng chưa cho bạn vào cuộc họp này');
    }
  }

  Future<void> _checkKnock() async {
    final id = _knockId;
    if (!mounted || id == null) return;
    try {
      final r = await api.call('GET', '/knocks/$id');
      if (mounted && _knockId == id) await _handle(r);
    } on ApiException catch (e) {
      if (!mounted || _knockId != id) return;
      if (e.status == 0 || e.status >= 500) {
        _poll = Timer(const Duration(seconds: 4), _checkKnock);
      } else {
        setState(() => _knockId = null);
        toast(context, e.message);
      }
    }
    _refresh();
  }

  void _rejoin() {
    setState(() { _admission = null; _ended = null; _knockId = null; });
    if (_camera) unawaited(_startPreview());
  }

  @override
  void dispose() {
    _poll?.cancel();
    api.removeListener(_refresh);
    _stopPreview();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return _message(_error!, retry: false);
    if (_ended != null) return _message(_ended!, retry: true);
    final a = _admission;
    if (a != null) {
      return Theme(
        data: darkTheme,
        child: RoomPage(
          admission: a,
          mic: _mic,
          camera: _camera,
          onLeft: (reason) => mounted ? setState(() => _ended = reason) : null,
        ),
      );
    }
    final m = _meeting;
    if (m == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return _lobby(m);
  }

  Widget _message(String text, {required bool retry}) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, spacing: 24, children: [
              Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall),
              Wrap(spacing: 12, runSpacing: 12, children: [
                if (retry) OutlinedButton(onPressed: _rejoin, child: const Text('Tham gia lại')),
                FilledButton(onPressed: () => context.go('/'), child: const Text('Về trang chủ')),
              ]),
            ]),
          ),
        ),
      );

  Widget _lobby(Meeting m) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final text = Theme.of(context).textTheme;
    final waiting = _knockId != null;

    final preview = AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: ColoredBox(
          color: roomBg,
          child: Stack(fit: StackFit.expand, children: [
            if (_preview != null)
              VideoTrackRenderer(_preview!, fit: VideoViewFit.cover)
            else
              Center(
                  child: Text(_camera ? 'Đang mở camera…' : 'Camera đang tắt',
                      style: const TextStyle(color: Colors.white70, fontSize: 16))),
            Positioned(
              left: 0,
              right: 0,
              bottom: 16,
              child: Row(mainAxisAlignment: MainAxisAlignment.center, spacing: 14, children: [
                RoundControl(
                    icon: _mic ? Icons.mic : Icons.mic_off,
                    label: _mic ? 'Tắt micro' : 'Bật micro',
                    alert: !_mic,
                    onTap: () => setState(() => _mic = !_mic)),
                RoundControl(
                    icon: _camera ? Icons.videocam : Icons.videocam_off,
                    label: _camera ? 'Tắt camera' : 'Bật camera',
                    alert: !_camera,
                    onTap: _toggleCamera),
              ]),
            ),
          ]),
        ),
      ),
    );

    final form = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(m.title, style: text.headlineSmall!.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text('Chủ phòng: ${m.hostName}', style: const TextStyle(color: Colors.black54)),
      const SizedBox(height: 28),
      if (waiting) ...[
        const LinearProgressIndicator(),
        const SizedBox(height: 16),
        const Text('Đang chờ chủ phòng cho bạn vào…'),
        const SizedBox(height: 16),
        OutlinedButton(
            onPressed: () {
              _poll?.cancel();
              setState(() => _knockId = null);
            },
            child: const Text('Hủy yêu cầu')),
      ] else ...[
        if (api.user == null) ...[
          TextField(
              controller: _name,
              maxLength: 60,
              onSubmitted: (_) => _join(),
              decoration: const InputDecoration(labelText: 'Tên của bạn', counterText: '')),
          const SizedBox(height: 14),
        ] else ...[
          Text('Bạn tham gia với tên ${api.user!.name}'),
          const SizedBox(height: 14),
        ],
        FilledButton(
            onPressed: _busy ? null : _join,
            child: Text(m.waitingRoom && api.user?.id != m.hostId ? 'Xin tham gia' : 'Tham gia ngay')),
        if (api.user == null) TextButton(onPressed: () => showAuthDialog(context), child: const Text('Đăng nhập')),
      ],
    ]);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 1120 : 560),
              child: wide
                  ? Row(children: [Expanded(flex: 7, child: preview), const SizedBox(width: 56), Expanded(flex: 4, child: form)])
                  : Column(children: [preview, const SizedBox(height: 28), form]),
            ),
          ),
        ),
      ),
    );
  }
}
