import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_state.dart';
import '../data/services.dart';
import 'phone_field.dart';
import 'widgets.dart';

final _privacy = Uri.parse('https://github.com/vsusa2-oss/CartCrew#your-information-read-this-before-you-install');

class SignInScreen extends StatelessWidget {
  const SignInScreen({super.key});

  Future<void> _email(BuildContext context) async {
    final app = AppState.read(context);
    final text = TextEditingController();
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true,
      builder: (sheet) => _SheetBody(children: [
        Text('Sign in by email', style: Theme.of(sheet).textTheme.titleLarge),
        const Text("We'll email you a link. Open it on this phone."),
        TextField(controller: text, autofocus: true, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email], decoration: const InputDecoration(labelText: 'Email')),
        ActionButton(
          label: 'Email me a link',
          onPressed: () async {
            final email = text.text.trim();
            if (!RegExp(r'^\S+@\S+\.\S+$').hasMatch(email)) throw const AppError('Enter a valid email address.');
            await app.auth.sendEmailLink(email);
            if (sheet.mounted) Navigator.pop(sheet);
            app.say('Check $email for your sign-in link.');
          },
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 16, children: [
                Text('CartCrew', style: text.headlineMedium?.copyWith(color: Theme.of(context).colorScheme.primary)),
                Text('One shopping list for everyone at home.', style: text.headlineSmall),
                if (app.openSample != null)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
                        const Text('This is the demo build. Nothing leaves your phone, and it starts fresh each time.'),
                        ActionButton(label: 'Open the sample home', onPressed: app.openSample),
                        const Text('Or sign in with any valid number and the code 123456 to see the setup steps.'),
                      ]),
                    ),
                  ),
                const PhoneVerify(purpose: OtpPurpose.signIn),
                const Row(spacing: 12, children: [Expanded(child: Divider()), Text('or'), Expanded(child: Divider())]),
                ActionButton(label: 'Continue with Google', outlined: true, onPressed: app.online ? app.auth.google : null),
                TextButton(onPressed: app.online ? () => _email(context) : null, child: const Text('Email me a sign-in link')),
                TextButton(onPressed: () => launchUrl(_privacy, mode: LaunchMode.externalApplication), child: const Text('What CartCrew keeps and who can see it')),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 16, children: children)),
  );
}

/// Five wrong codes lock a number for 15 minutes, also across restarts.
class OtpLock {
  OtpLock(this._prefs, this.phone);
  final SharedPreferences _prefs;
  final String phone;
  static const maxTries = 5, lockFor = Duration(minutes: 15);

  Duration? get remaining {
    final until = _prefs.getInt('otpLock:$phone');
    if (until == null) return null;
    final left = DateTime.fromMillisecondsSinceEpoch(until).difference(DateTime.now());
    return left.isNegative ? null : left;
  }

  /// Returns how many tries are left.
  Future<int> miss() async {
    final n = (_prefs.getInt('otpMiss:$phone') ?? 0) + 1;
    if (n < maxTries) {
      await _prefs.setInt('otpMiss:$phone', n);
      return maxTries - n;
    }
    await _prefs.remove('otpMiss:$phone');
    await _prefs.setInt('otpLock:$phone', DateTime.now().add(lockFor).millisecondsSinceEpoch);
    return 0;
  }

  Future<void> clear() => _prefs.remove('otpMiss:$phone');
}

/// Phone number, then the 6-digit code. Used for sign-in, for linking a number, and to confirm identity.
class PhoneVerify extends StatefulWidget {
  const PhoneVerify({super.key, required this.purpose, this.fixedPhone, this.onDone});
  final OtpPurpose purpose;

  /// The number to confirm when the person can't choose another.
  final String? fixedPhone;
  final VoidCallback? onDone;
  @override
  State<PhoneVerify> createState() => _PhoneVerifyState();
}

class _PhoneVerifyState extends State<PhoneVerify> {
  static const _ttl = Duration(minutes: 5), _cooldown = Duration(seconds: 60);
  late String? _phone = widget.fixedPhone;
  final _code = TextEditingController();
  String? _verificationId, _error;
  DateTime? _sentAt;
  bool _checking = false;
  Timer? _tick;

  Duration get _age => DateTime.now().difference(_sentAt!);
  bool get _expired => _age >= _ttl;
  OtpLock get _lock => OtpLock(AppState.read(context).prefs, _phone!);

  Future<void> _send() async {
    final app = AppState.read(context);
    final left = _lock.remaining;
    if (left != null) throw AppError('Too many wrong codes. Try again in ${left.inMinutes + 1} min.');
    if (!app.online) throw const AppError("You're offline. Connect to get a code.");
    final id = await app.auth.sendCode(_phone!, widget.purpose, onAuto: () => widget.onDone?.call());
    if (!mounted || id.isEmpty) return;
    _code.clear();
    setState(() {
      _verificationId = id;
      _sentAt = DateTime.now();
      _error = null;
    });
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  Future<void> _verify() async {
    if (_checking || _expired || _code.text.length != 6) return;
    final app = AppState.read(context), lock = _lock;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      await app.auth.verifyCode(_verificationId!, _code.text, widget.purpose);
      await lock.clear();
      widget.onDone?.call();
    } on AppError catch (e) {
      _error = e.message;
      if (e.code == 'invalid-verification-code') {
        final left = await lock.miss();
        _error = left == 0 ? 'Too many wrong codes. Try again in 15 min.' : "Code doesn't match — $left ${left == 1 ? 'attempt' : 'attempts'} left";
        if (left == 0) _verificationId = null;
      }
      _code.clear();
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  void dispose() {
    _tick?.cancel();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    if (_verificationId == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
        if (!app.online) const ConnectionNotice(offlineText: "You're offline. Connect to sign in."),
        if (widget.fixedPhone == null) PhoneField(onChanged: (p) => setState(() => _phone = p)),
        ActionButton(label: 'Text me a code', onPressed: _phone == null || !app.online ? null : _send),
        if (_error != null) ErrorLine(_error!),
      ]);
    }
    final wait = (_cooldown - _age).inSeconds;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
      Text('Enter the code we sent to $_phone'),
      AutofillGroup(
        child: TextField(
          controller: _code, autofocus: true, enabled: !_expired && !_checking, keyboardType: TextInputType.number, maxLength: 6,
          autofillHints: const [AutofillHints.oneTimeCode], inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(letterSpacing: 8),
          decoration: InputDecoration(labelText: '6-digit code', counterText: '', errorText: _expired ? 'That code has expired. Send a new one.' : _error),
          onChanged: (_) {
            setState(() {});
            unawaited(_verify());
          },
        ),
      ),
      FilledButton(
        onPressed: _expired || _checking || _code.text.length != 6 ? null : _verify,
        child: Text(_checking ? 'Checking…' : 'Verify'),
      ),
      if (wait > 0) Text('Resend code in $wait s', textAlign: TextAlign.center) else ActionButton(label: 'Resend code', outlined: true, onPressed: _send),
      if (widget.fixedPhone == null) TextButton(onPressed: () => setState(() => _verificationId = null), child: const Text('Use a different number')),
    ]);
  }
}
