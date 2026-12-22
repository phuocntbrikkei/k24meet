import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/auth_dialog.dart';

/// Nhận mã "abc-defg-hij", "abcdefghij" hoặc cả đường link.
String? parseCode(String input) {
  final last = input.trim().toLowerCase().split(RegExp(r'[?#]')).first.split('/').lastWhere((s) => s.isNotEmpty, orElse: () => '');
  final letters = last.replaceAll(RegExp(r'[\s-]'), '');
  if (!RegExp(r'^[a-z]{10}$').hasMatch(letters)) return null;
  return '${letters.substring(0, 3)}-${letters.substring(3, 7)}-${letters.substring(7)}';
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _code = TextEditingController();
  Future<List<Meeting>>? _meetings;
  int? _loadedFor;

  @override
  void initState() {
    super.initState();
    api.addListener(_onUser);
    _onUser();
  }

  void _onUser() {
    if (api.user?.id != _loadedFor) {
      _loadedFor = api.user?.id;
      _meetings = api.user == null ? null : api.meetings();
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    api.removeListener(_onUser);
    _code.dispose();
    super.dispose();
  }

  void _join() {
    final code = parseCode(_code.text);
    if (code == null) return toast(context, 'Mã cuộc họp gồm 10 chữ cái, ví dụ abc-defg-hij');
    context.go('/$code');
  }

  Future<void> _create() async {
    if (api.user == null && !await showAuthDialog(context)) return;
    if (!mounted) return;
    final m = await showDialog<Meeting>(context: context, builder: (_) => const _CreateDialog());
    if (m != null && mounted) context.go('/${m.code}');
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final text = Theme.of(context).textTheme;
    final u = api.user;

    final intro = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Họp trực tuyến,\nvào là gặp nhau.',
          style: text.displaySmall!.copyWith(fontWeight: FontWeight.w700, height: 1.2, fontSize: wide ? 46 : 34)),
      const SizedBox(height: 16),
      Text('Tạo phòng, gửi link và bắt đầu nói chuyện. Người được mời không cần tài khoản.',
          style: text.titleMedium!.copyWith(color: Colors.black54, height: 1.5)),
      const SizedBox(height: 32),
      Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
        FilledButton.icon(onPressed: _create, icon: const Icon(Icons.video_call_outlined), label: const Text('Cuộc họp mới')),
        SizedBox(
          width: 250,
          child: TextField(
            controller: _code,
            onSubmitted: (_) => _join(),
            decoration: const InputDecoration(labelText: 'Nhập mã hoặc link', prefixIcon: Icon(Icons.keyboard_outlined)),
          ),
        ),
        TextButton(onPressed: _join, child: const Text('Tham gia')),
      ]),
    ]);

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    const Icon(Icons.videocam_rounded, color: brand, size: 30),
                    const SizedBox(width: 8),
                    Text('K24 Meet', style: text.titleLarge!.copyWith(fontWeight: FontWeight.w700)),
                    const Spacer(),
                    if (u == null)
                      OutlinedButton(onPressed: () => showAuthDialog(context), child: const Text('Đăng nhập'))
                    else
                      PopupMenuButton<void>(
                        tooltip: 'Tài khoản',
                        itemBuilder: (_) => [
                          PopupMenuItem(enabled: false, child: Text('${u.name}\n${u.email}')),
                          PopupMenuItem(onTap: api.logout, child: const Text('Đăng xuất')),
                        ],
                        child: CircleAvatar(
                            backgroundColor: brand,
                            foregroundColor: Colors.white,
                            child: Text(u.name.characters.first.toUpperCase())),
                      ),
                  ]),
                  SizedBox(height: wide ? 96 : 48),
                  if (wide)
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(flex: 6, child: intro),
                      const SizedBox(width: 64),
                      Expanded(flex: 5, child: _history()),
                    ])
                  else ...[intro, const SizedBox(height: 48), _history()],
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _history() {
    final title = Text('Phòng của bạn', style: Theme.of(context).textTheme.titleMedium!.copyWith(fontWeight: FontWeight.w600));
    Widget note(String s) => Padding(
        padding: const EdgeInsets.only(top: 12), child: Text(s, style: const TextStyle(color: Colors.black54, height: 1.5)));
    if (_meetings == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        title,
        note('Đăng nhập để tạo phòng và xem lại các phòng bạn đã tạo.'),
      ]);
    }
    return FutureBuilder(
      future: _meetings,
      builder: (context, snap) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        title,
        if (snap.hasError)
          note('${snap.error}')
        else if (!snap.hasData)
          const Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())
        else if (snap.data!.isEmpty)
          note('Chưa có phòng nào. Bấm "Cuộc họp mới" để tạo phòng đầu tiên.')
        else
          for (final m in snap.data!.take(8))
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${m.code}  ·  ${m.createdAt.day}/${m.createdAt.month}/${m.createdAt.year}'),
              trailing: IconButton(
                tooltip: 'Sao chép link',
                icon: const Icon(Icons.copy_rounded, size: 20),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: m.link));
                  if (context.mounted) toast(context, 'Đã sao chép link');
                },
              ),
              onTap: () => context.go('/${m.code}'),
            ),
      ]),
    );
  }
}

class _CreateDialog extends StatefulWidget {
  const _CreateDialog();
  @override
  State<_CreateDialog> createState() => _CreateDialogState();
}

class _CreateDialogState extends State<_CreateDialog> {
  final _title = TextEditingController();
  bool _waiting = true, _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() => _busy = true);
    try {
      final m = await api.createMeeting(_title.text, _waiting);
      if (mounted) Navigator.pop(context, m);
    } on ApiException catch (e) {
      if (mounted) setState(() { _busy = false; _error = e.message; });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Cuộc họp mới'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: _title,
                autofocus: true,
                maxLength: 120,
                onSubmitted: (_) => _busy ? null : _submit(),
                decoration: InputDecoration(labelText: 'Tên cuộc họp (không bắt buộc)', counterText: '', errorText: _error)),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Duyệt người tham gia'),
              subtitle: const Text('Mọi người chờ bạn cho phép mới vào được'),
              value: _waiting,
              onChanged: (v) => setState(() => _waiting = v),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Hủy')),
          FilledButton(onPressed: _busy ? null : _submit, child: const Text('Tạo phòng')),
        ],
      );
}
