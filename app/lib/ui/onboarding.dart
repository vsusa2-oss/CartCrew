import 'dart:async';

import 'package:image_picker/image_picker.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/services.dart';
import 'sign_in.dart';
import 'widgets.dart';

class _Page extends StatelessWidget {
  const _Page({required this.title, required this.children, this.signOut = true});
  final bool signOut;
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(actions: [if (signOut) TextButton(onPressed: AppState.read(context).signOut, child: const Text('Sign out'))]),
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 16, children: [Text(title, style: Theme.of(context).textTheme.headlineSmall), ...children]),
          ),
        ),
      ),
    ),
  );
}

class NameScreen extends StatefulWidget {
  const NameScreen({super.key});
  @override
  State<NameScreen> createState() => _NameScreenState();
}

class _NameScreenState extends State<NameScreen> {
  final _name = TextEditingController();
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Page(title: 'What does your family call you?', children: [
    const Text('This is the name people at home see next to what you add and buy.'),
    TextField(controller: _name, autofocus: true, maxLength: 60, textCapitalization: TextCapitalization.words, autofillHints: const [AutofillHints.givenName], decoration: const InputDecoration(labelText: 'Your name'), onChanged: (_) => setState(() {})),
    ActionButton(label: 'Continue', onPressed: tidy(_name.text).isEmpty ? null : () => AppState.read(context).saveName(_name.text)),
  ]);
}

class PermissionsScreen extends StatelessWidget {
  const PermissionsScreen({super.key});
  @override
  Widget build(BuildContext context) => _Page(title: 'Allow everything once', children: [
    const Text('Your phone asks about each of these in turn. Choose "While using the app" and it won\'t ask again.'),
    for (final (icon, title, why) in const [
      (Icons.notifications_outlined, 'Notifications', 'When family adds or buys something'),
      (Icons.mic_none, 'Microphone', 'To add things by voice'),
      (Icons.location_on_outlined, 'Location', 'To find stores near you'),
    ])
      ListTile(contentPadding: EdgeInsets.zero, leading: Icon(icon), title: Text(title), subtitle: Text(why)),
    ActionButton(label: 'Allow all', onPressed: () => AppState.read(context).answerAll(ask: true)),
    TextButton(onPressed: () => AppState.read(context).answerAll(ask: false), child: const Text('Not now')),
  ]);
}

class LinkPhoneScreen extends StatelessWidget {
  const LinkPhoneScreen({super.key});
  @override
  Widget build(BuildContext context) => _Page(title: 'Add your phone number', children: [
    const Text('Invites are sent to phone numbers. Verify yours once so an invite from your family can find you.'),
    const PhoneVerify(purpose: OtpPurpose.link),
    TextButton(onPressed: AppState.read(context).skipPhone, child: const Text("Skip, I'm starting a new home")),
  ]);
}

/// For someone who is signed in but not in a home yet.
class HomeSetupScreen extends StatefulWidget {
  const HomeSetupScreen({super.key, this.another = false});

  /// For someone who already has a home.
  final bool another;
  @override
  State<HomeSetupScreen> createState() => _HomeSetupScreenState();
}

class _HomeSetupScreenState extends State<HomeSetupScreen> {
  final _code = TextEditingController();
  @override
  void initState() {
    super.initState();
    if (widget.another) unawaited(AppState.read(context).findInvites(addHome: true));
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final text = Theme.of(context).textTheme;
    return _Page(title: widget.another ? 'Add another home' : 'Set up your home', signOut: !widget.another, children: [
      if (app.joinError != null) ErrorLine(app.joinError!),
      for (final i in app.foundInvites)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
              Text('You are invited to ${i.householdName}', style: text.titleMedium),
              ActionButton(label: 'Join ${i.householdName}', onPressed: () => app.api.acceptInvite(found: i)),
            ]),
          ),
        ),
      FilledButton.icon(
        onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const HomeFormScreen())),
        icon: const Icon(Icons.home_outlined), label: const Text('Create a new home'),
      ),
      const Divider(),
      Text('Have a code?', style: text.titleMedium),
      TextField(controller: _code, maxLength: 6, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: '6-character code', counterText: ''), onChanged: (_) => setState(() {})),
      ActionButton(
        label: 'Join with code', outlined: true,
        onPressed: _code.text.trim().length != 6 ? null : () async {
          if (app.account?.phone == null) throw const AppError('Verify your phone number first, then enter the code.');
          await app.api.acceptInvite(code: _code.text);
        },
      ),
      if (app.account?.phone == null)
        TextButton(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (page) => _Page(title: 'Add your phone number', children: [PhoneVerify(purpose: OtpPurpose.link, onDone: () => Navigator.maybePop(page))]))),
          child: const Text('Verify your phone number'),
        ),
    ]);
  }
}

/// Creates a home, or edits the current one.
class HomeFormScreen extends StatefulWidget {
  const HomeFormScreen({super.key, this.existing});
  final Household? existing;
  @override
  State<HomeFormScreen> createState() => _HomeFormScreenState();
}

class _HomeFormScreenState extends State<HomeFormScreen> {
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _postal = TextEditingController(text: widget.existing?.postalCode);
  late final _address = TextEditingController(text: widget.existing?.address);
  late Country _country = widget.existing?.country ?? AppState.read(context).country;
  String? _photoUrl;

  @override
  void dispose() {
    _name.dispose();
    _postal.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<void> _photo() async {
    final api = AppState.read(context).api;
    final file = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1200, imageQuality: 80);
    if (file == null) return;
    final url = await api.uploadPhoto(await file.readAsBytes());
    if (mounted) setState(() => _photoUrl = url);
  }

  Future<void> _save() async {
    final app = AppState.read(context), nav = Navigator.of(context);
    if (!_country.validPostal(_postal.text)) throw AppError("That ${_country.postalLabel} doesn't look right. Example: ${_country.postalHint}");
    final address = tidy(_address.text).isEmpty ? null : tidy(_address.text);
    if (widget.existing == null) {
      // Joining the home changes the profile, and the app then opens it by itself.
      await app.api.createHousehold(name: tidy(_name.text), country: _country, postalCode: _postal.text.trim().toUpperCase(), address: address, photoUrl: _photoUrl);
    } else {
      await app.saveHome(name: _name.text, country: _country, postalCode: _postal.text, address: address);
      nav.pop();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.existing == null ? 'Create a home' : 'Edit home')),
    body: ListView(padding: const EdgeInsets.all(24), children: [
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 16, children: [
        TextField(controller: _name, maxLength: 60, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Home name', hintText: 'The Sharma Home'), onChanged: (_) => setState(() {})),
        DropdownButtonFormField<Country>(
          initialValue: _country, decoration: const InputDecoration(labelText: 'Country'),
          items: [for (final c in Country.values) DropdownMenuItem(value: c, child: Text(c.label))],
          onChanged: (c) => setState(() => _country = c!),
        ),
        TextField(
          controller: _postal, textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(labelText: _country.postalLabel, hintText: _country.postalHint, helperText: 'Used to find stores near you'),
          onChanged: (_) => setState(() {}),
        ),
        TextField(
          controller: _address, maxLength: 200, minLines: 2, maxLines: 3, keyboardType: TextInputType.streetAddress, textCapitalization: TextCapitalization.words, autofillHints: const [AutofillHints.fullStreetAddress],
          decoration: const InputDecoration(labelText: 'Full address (optional)', hintText: 'House number, street, city', helperText: 'Only members of your home can see it', counterText: '', alignLabelWithHint: true),
        ),
        if (widget.existing == null) ...[
          if (_photoUrl != null) ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.network(_photoUrl!, height: 140, fit: BoxFit.cover, semanticLabel: 'Home photo')),
          ActionButton(label: _photoUrl == null ? 'Add a home photo (optional)' : 'Change photo', icon: Icons.photo_outlined, outlined: true, onPressed: _photo),
        ],
        ActionButton(label: widget.existing == null ? 'Create home' : 'Save', onPressed: tidy(_name.text).length < 2 || _postal.text.trim().isEmpty ? null : _save),
      ]),
    ]),
  );
}

/// Null when the person says no or location is off; the postal code still works then.
Future<Position?> currentPosition() async {
  try {
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return null;
    return await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.low, timeLimit: Duration(seconds: 10)));
  } catch (_) {
    return null;
  }
}
