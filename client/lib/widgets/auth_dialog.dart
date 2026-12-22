import 'package:flutter/material.dart';

import '../api.dart';

Future<bool> showAuthDialog(BuildContext context) async =>
    await showDialog<bool>(context: context, builder: (_) => const _AuthDialog()) ?? false;

class _AuthDialog extends StatefulWidget {
  const _AuthDialog();
  @override
  State<_AuthDialog> createState() => _AuthDialogState();
}

class _AuthDialogState extends State<_AuthDialog> {
  final _email = TextEditingController(), _name = TextEditingController(), _password = TextEditingController();
  bool _register = false, _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_email, _name, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      _register
          ? await api.register(_email.text, _name.text, _password.text)
          : await api.login(_email.text, _password.text);
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() { _busy = false; _error = e.message; });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(_register ? 'Tạo tài khoản' : 'Đăng nhập'),
        content: SizedBox(
          width: 360,
          child: AutofillGroup(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, spacing: 14, children: [
                const SizedBox(height: 2),
                if (_register)
                  TextField(
                      controller: _name,
                      autofillHints: const [AutofillHints.name],
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(labelText: 'Tên hiển thị')),
                TextField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Email')),
                TextField(
                    controller: _password,
                    obscureText: true,
                    autofillHints: [_register ? AutofillHints.newPassword : AutofillHints.password],
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(labelText: 'Mật khẩu', helperText: _register ? 'Ít nhất 8 ký tự' : null)),
                if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                TextButton(
                    onPressed: () => setState(() { _register = !_register; _error = null; }),
                    child: Text(_register ? 'Đã có tài khoản? Đăng nhập' : 'Chưa có tài khoản? Đăng ký')),
              ]),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Hủy')),
          FilledButton(onPressed: _busy ? null : _submit, child: Text(_register ? 'Đăng ký' : 'Đăng nhập')),
        ],
      );
}
