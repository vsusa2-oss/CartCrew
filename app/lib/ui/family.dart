import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/services.dart';
import 'assistants.dart';
import 'onboarding.dart';
import 'phone_field.dart';
import 'sign_in.dart';
import 'widgets.dart';

/// Each home has its own address, shops, lists and family.
Future<void> openHomes(BuildContext context) => showModalBottomSheet<void>(
  context: context, isScrollControlled: true, useSafeArea: true,
  builder: (sheet) {
    final app = AppState.of(sheet);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Your homes', style: Theme.of(sheet).textTheme.titleLarge)),
        for (final h in app.homes)
          ListTile(
            leading: const Icon(Icons.home_outlined), title: Text(h.name), subtitle: Text('${h.postalCode}, ${h.country.label}'),
            selected: h.id == app.household?.id, trailing: h.id == app.household?.id ? const Icon(Icons.check, semanticLabel: 'Open now') : null,
            onTap: () {
              Navigator.pop(sheet);
              if (h.id != app.household?.id) unawaited(app.openHome(h.id).catchError((Object _) => app.say("Couldn't open ${h.name}.")));
            },
          ),
        ListTile(
          leading: const Icon(Icons.add_home_outlined), title: const Text('Add another home'), subtitle: const Text('Create one, or join with a code or invite'), enabled: app.online,
          onTap: () {
            final nav = Navigator.of(sheet)..pop();
            nav.push(MaterialPageRoute<void>(builder: (_) => const HomeSetupScreen(another: true)));
          },
        ),
      ]),
    );
  },
);

class FamilyTab extends StatefulWidget {
  const FamilyTab({super.key});
  @override
  State<FamilyTab> createState() => _FamilyTabState();
}

class _FamilyTabState extends State<FamilyTab> {
  // Keeps the resend countdowns moving.
  late final Timer _tick = Timer.periodic(const Duration(seconds: 1), (_) {
    if (AppState.read(context).invites.any((i) => DateTime.now().difference(i.lastSentAt).inSeconds <= 60)) setState(() {});
  });
  @override
  void initState() {
    super.initState();
    _tick.isActive;
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  Future<void> _act(Future<void> Function() run, String done) async {
    final app = AppState.read(context);
    try {
      await run();
      app.say(done);
    } on AppError catch (e) {
      app.say(e.message);
    }
  }

  Future<void> _remove(Member m) async {
    final app = AppState.read(context);
    if (await confirm(context, title: 'Remove ${m.name}?', body: "They lose access to this home's lists right away. The home code changes too, so the old one won't let them back in.", action: 'Remove')) {
      await _act(() => app.api.manageMember(app.household!.id, m.uid, 'remove'), '${m.name} was removed');
    }
  }

  Future<void> _resend(Invite i) async {
    final app = AppState.read(context);
    try {
      final sent = await app.api.resendInvite(app.household!.id, i.id);
      if (mounted) await _shareInvite(context, sent, null);
    } on AppError catch (e) {
      app.say(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), home = app.household;
    final text = Theme.of(context).textTheme;
    if (home == null) return const SingleChildScrollView(child: Skeleton());
    void edit() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HomeFormScreen(existing: home)));
    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
      const ConnectionNotice(),
      const SizedBox(height: 8),
      Card(
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (home.photoUrl != null) Image.network(home.photoUrl!, height: 120, fit: BoxFit.cover, semanticLabel: 'Photo of ${home.name}'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Home code'),
                Text(home.code, style: text.headlineSmall?.copyWith(letterSpacing: 3)),
                Text('Anyone with this code can join. Share it only with family.', style: text.bodySmall),
              ])),
              IconButton(tooltip: 'Copy home code', icon: const Icon(Icons.copy), onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: home.code)));
                showMessage(context, 'Code copied');
              }),
              IconButton(tooltip: 'Share home code', icon: const Icon(Icons.share_outlined), onPressed: () => SharePlus.instance.share(ShareParams(text: 'Join "${home.name}" on CartCrew with the code ${home.code}'))),
            ]),
          ),
          if (home.address != null || app.isAdmin)
            ListTile(
              leading: const Icon(Icons.home_outlined), title: Text(home.address ?? 'Add your address'), subtitle: home.address == null ? const Text('Optional') : null,
              trailing: app.isAdmin ? const Icon(Icons.chevron_right) : null, onTap: app.isAdmin ? edit : null,
            ),
        ]),
      ),
      const SizedBox(height: 20),
      Text('Members (${app.members.length} of 15)', style: text.titleMedium),
      for (final m in app.members)
        ListTile(
          contentPadding: EdgeInsets.zero, leading: Avatar(m.name), title: Text(m.uid == app.uid ? '${m.name} (you)' : m.name),
          subtitle: Text([m.isAdmin ? 'Admin' : 'Member', if (m.phoneMasked.isNotEmpty) m.phoneMasked, if (m.lastActiveAt != null) 'active ${ago(m.lastActiveAt!)}'].join(' · ')),
          trailing: !app.isAdmin || m.uid == app.uid ? null : PopupMenuButton<void>(tooltip: 'Manage ${m.name}', itemBuilder: (_) => [
            PopupMenuItem(
              onTap: () => _act(() => app.api.manageMember(home.id, m.uid, m.isAdmin ? 'demote' : 'promote'), m.isAdmin ? '${m.name} is now a member' : '${m.name} is now an admin'),
              child: Text(m.isAdmin ? 'Make member' : 'Make admin'),
            ),
            PopupMenuItem(onTap: () => _remove(m), child: const Text('Remove from home')),
          ]),
        ),
      if (app.isAdmin) ...[
        const SizedBox(height: 16),
        Text('Pending invites', style: text.titleMedium),
        if (app.invites.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('Share your home code or invite by phone')),
        for (final i in app.invites)
          Builder(builder: (context) {
            final wait = 60 - DateTime.now().difference(i.lastSentAt).inSeconds;
            final left = i.expiresAt.difference(DateTime.now());
            return ListTile(
              contentPadding: EdgeInsets.zero, title: Text(i.phoneMasked),
              subtitle: Text('${i.isAdmin ? 'Admin' : 'Member'} · code ${i.code} · ${left.isNegative ? 'expired' : left.inHours < 24 ? 'expires in ${left.inHours} h' : 'expires in ${left.inDays} d'}'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                TextButton(onPressed: wait > 0 || !app.online ? null : () => _resend(i), child: Text(wait > 0 ? '$wait s' : 'Resend')),
                TextButton(onPressed: app.online ? () => _act(() => app.api.revokeInvite(home.id, i.id), 'Invite withdrawn') : null, child: const Text('Revoke')),
              ]),
            );
          }),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: app.online ? () => showModalBottomSheet<void>(context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => const _InviteSheet()) : null,
          icon: const Icon(Icons.person_add_alt), label: const Text('Invite by phone'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: edit, child: const Text('Edit home')),
      ],
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: () => openHomes(context), icon: const Icon(Icons.other_houses_outlined), label: const Text('Switch or add a home')),
    ]);
  }
}

class _InviteSheet extends StatefulWidget {
  const _InviteSheet();
  @override
  State<_InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends State<_InviteSheet> {
  String? _phone;
  bool _admin = false;

  Future<void> _send() async {
    final app = AppState.read(context), nav = Navigator.of(context), phone = _phone!;
    final sent = await app.api.sendPhoneInvite(app.household!.id, phone, admin: _admin);
    final under = nav.context;
    nav.pop();
    if (under.mounted) await _shareInvite(under, sent, phone);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 16, children: [
      Text('Invite by phone', style: Theme.of(context).textTheme.titleLarge),
      PhoneField(country: AppState.of(context).country, contacts: true, autofocus: true, onChanged: (p) => setState(() => _phone = p)),
      SegmentedButton<bool>(
        segments: const [ButtonSegment(value: false, label: Text('Member')), ButtonSegment(value: true, label: Text('Admin'))],
        selected: {_admin}, onSelectionChanged: (s) => setState(() => _admin = s.first),
      ),
      Text(_admin ? 'Admins can also invite and remove people.' : 'Members can add, edit and buy items.'),
      ActionButton(label: 'Create invite', onPressed: _phone == null ? null : _send),
    ]),
  );
}

Future<void> _shareInvite(BuildContext context, SentInvite sent, String? phone) {
  final home = AppState.read(context).household?.name ?? 'our home';
  final message = 'Join "$home" on CartCrew, our shared shopping list: ${sent.joinUrl} (code ${sent.code})';
  return showModalBottomSheet<void>(
    context: context, useSafeArea: true,
    builder: (sheet) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
        Text(sent.smsSent ? 'Invite texted' : 'Invite ready to share', style: Theme.of(sheet).textTheme.titleLarge),
        Text('${sent.smsSent ? 'You can also send it yourself.' : 'Send it yourself so it reaches them.'} The link and the code ${sent.code} work for 7 days, only with their phone number.'),
        FilledButton.icon(
          onPressed: () => launchUrl(Uri.https('wa.me', phone == null ? '/' : '/${phone.substring(1)}', {'text': message}), mode: LaunchMode.externalApplication),
          icon: const Icon(Icons.chat_outlined), label: const Text('Share on WhatsApp'),
        ),
        OutlinedButton.icon(onPressed: () => SharePlus.instance.share(ShareParams(text: message)), icon: const Icon(Icons.share_outlined), label: const Text('Share another way')),
      ]),
    ),
  );
}

class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});

  Future<void> _signOut(BuildContext context) async {
    final app = AppState.read(context);
    if (app.pendingCount > 0 &&
        !await confirm(context, title: 'Sign out now?', body: "${app.pendingCount} changes haven't synced yet and will be lost. Connect to the internet first to keep them.", action: 'Sign out anyway')) {
      return;
    }
    await app.signOut();
  }

  Future<void> _leave(BuildContext context) async {
    final app = AppState.read(context), home = app.household!;
    final last = app.members.length == 1;
    if (!await confirm(context, title: 'Leave ${home.name}?', body: last ? 'You are the only member, so the home and all its lists are deleted for good.' : 'You lose access to its lists. You can rejoin with an invite.', action: last ? 'Leave and delete' : 'Leave')) return;
    try {
      await app.api.manageMember(home.id, app.uid, 'remove');
    } on AppError catch (e) {
      app.say(e.code == 'TRANSFER_ADMIN' ? 'You are the only admin. Make someone else an admin first.' : e.message);
    }
  }

  Future<void> _name(BuildContext context) async {
    final app = AppState.read(context), text = TextEditingController(text: app.profile?.displayName);
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Your name'), content: TextField(controller: text, autofocus: true, maxLength: 60),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            if (tidy(text.text).isEmpty) return;
            unawaited(app.saveName(text.text));
            Navigator.pop(dialog);
          }, child: const Text('Save')),
        ],
      ),
    );
  }

  Future<void> _quietHours(BuildContext context) async {
    final app = AppState.read(context);
    if (app.profile?.quietHours != null) return app.saveQuietHours(null);
    final start = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 22, minute: 0), helpText: 'Quiet from');
    if (start == null || !context.mounted) return;
    final end = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 7, minute: 0), helpText: 'Quiet until');
    if (end == null) return;
    String f(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    await app.saveQuietHours(QuietHours(f(start), f(end)));
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), q = app.profile?.quietHours;
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(children: [
        ListTile(leading: const Icon(Icons.badge_outlined), title: const Text('Your name'), subtitle: Text(app.profile?.displayName ?? ''), onTap: () => _name(context)),
        ListTile(
          leading: const Icon(Icons.phone_outlined), title: const Text('Phone number'), subtitle: Text(app.account?.phone ?? 'Not verified. Tap to add it.'),
          onTap: app.account?.phone != null ? null : () => Navigator.push(context, MaterialPageRoute<void>(builder: (page) => Scaffold(
            appBar: AppBar(title: const Text('Add your phone number')),
            body: ListView(padding: const EdgeInsets.all(24), children: [PhoneVerify(purpose: OtpPurpose.link, onDone: () => Navigator.maybePop(page))]),
          ))),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.bedtime_outlined), title: const Text('Quiet hours'),
          subtitle: Text(q == null ? 'Notifications arrive at any time' : 'No notifications from ${q.start} to ${q.end}'),
          value: q != null, onChanged: (_) => _quietHours(context),
        ),
        ListTile(
          leading: const Icon(Icons.assistant_outlined), title: const Text('AI assistants'), subtitle: const Text('Gemini, Siri, ChatGPT, Claude and others'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const AssistantsScreen())),
        ),
        const Divider(),
        ListTile(leading: const Icon(Icons.logout), title: const Text('Sign out'), onTap: () => _signOut(context)),
        if (app.household != null) ListTile(leading: const Icon(Icons.door_back_door_outlined), title: Text('Leave ${app.household!.name}'), onTap: () => _leave(context)),
        ListTile(
          leading: Icon(Icons.delete_forever_outlined, color: Theme.of(context).colorScheme.error), title: const Text('Delete account'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DeleteAccountScreen())),
        ),
      ]),
    );
  }
}

class DeleteAccountScreen extends StatefulWidget {
  const DeleteAccountScreen({super.key});
  @override
  State<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends State<DeleteAccountScreen> {
  bool _confirmed = false;

  Future<void> _delete() async {
    try {
      await AppState.read(context).deleteAccount();
    } on AppError catch (e) {
      if (e.code == 'REAUTH') setState(() => _confirmed = false);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final soleAdmin = app.isAdmin && app.members.length > 1 && app.members.where((m) => m.isAdmin).length == 1;
    void done() => setState(() => _confirmed = true);
    return Scaffold(
      appBar: AppBar(title: const Text('Delete account')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 16, children: [
          const Text('This deletes your profile, phone number and photos for good. Items you added or bought stay on the family list under "Deleted Member".'),
          if (soleAdmin)
            const ErrorLine('You are the only admin. Open the Family tab and make someone else an admin first.')
          else if (_confirmed)
            ActionButton(label: 'Delete my account for good', icon: Icons.delete_forever, onPressed: app.online ? _delete : null)
          else ...[
            Text("First, confirm it's you", style: Theme.of(context).textTheme.titleMedium),
            if (app.account?.phone != null) PhoneVerify(purpose: OtpPurpose.reauthenticate, fixedPhone: app.account!.phone, onDone: done),
            if (app.account?.email != null)
              ActionButton(label: 'Confirm with Google', outlined: true, onPressed: () async {
                await app.auth.google(reauthenticate: true);
                done();
              }),
          ],
        ]),
      ]),
    );
  }
}

class ActivityScreen extends StatelessWidget {
  const ActivityScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    IconData icon(String type) => switch (type) {
      'ITEM_ADDED' || 'ITEM_REOPENED' => Icons.add_shopping_cart,
      'ITEM_BOUGHT' => Icons.check_circle_outline,
      'ITEM_NOT_AVAILABLE' => Icons.remove_shopping_cart_outlined,
      'ITEM_MOVED' => Icons.swap_horiz,
      'MEMBER_JOINED' => Icons.waving_hand_outlined,
      _ => Icons.do_not_disturb_on_outlined,
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Activity')),
      body: app.activity.isEmpty
          ? const Center(child: EmptyState(icon: Icons.notifications_none, title: 'What your family adds and buys shows up here'))
          : ListView(children: [
              for (final a in app.activity) ListTile(leading: Icon(icon(a.type)), title: Text('${a.actorUid == app.uid ? 'You' : a.actorName} ${a.summary}'), subtitle: Text(ago(a.createdAt))),
            ]),
    );
  }
}
