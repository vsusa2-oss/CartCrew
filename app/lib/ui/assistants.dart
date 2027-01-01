import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/services.dart';
import 'widgets.dart';

/// Pick the assistant to use, and connect as many as you like.
class AssistantsScreen extends StatelessWidget {
  const AssistantsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final chosen = app.profile?.assistant ?? (ios ? Assistant.siri : Assistant.gemini);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('AI assistants')),
      body: RadioGroup<Assistant>(
        groupValue: chosen, onChanged: (a) => app.saveAssistant(a!),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
          const Text('Choose the assistant you want to use. You can connect more than one, and change your mind at any time.'),
          const SizedBox(height: 16),
          for (final a in Assistant.values) Padding(padding: const EdgeInsets.only(bottom: 10), child: _AssistantCard(a, chosen: a == chosen, ios: ios)),
          const SizedBox(height: 14),
          Text('Connected now', style: text.titleMedium),
          if (app.connectedApps.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No assistant has access to your home yet.')),
          for (final c in app.connectedApps)
            ListTile(
              contentPadding: EdgeInsets.zero, leading: Avatar(c.name), title: Text(c.name),
              subtitle: Text('${c.canWrite ? 'Can read and change your lists' : 'Can only read your lists'}\n${c.lastUsedAt == null ? 'Not used yet' : 'Last used ${ago(c.lastUsedAt!)}'}'),
              trailing: TextButton(onPressed: () => _disconnect(context, c), child: const Text('Disconnect')),
            ),
        ]),
      ),
    );
  }

  Future<void> _disconnect(BuildContext context, ConnectedApp c) async {
    final app = AppState.read(context);
    if (!await confirm(context, title: 'Disconnect ${c.name}?', body: 'It loses access to your home right away. You can connect it again later.', action: 'Disconnect')) return;
    try {
      await app.api.disconnectAssistant(c.id);
      app.say('${c.name} was disconnected');
    } on AppError catch (e) {
      app.say(e.message);
    }
  }
}

class _AssistantCard extends StatelessWidget {
  const _AssistantCard(this.a, {required this.chosen, required this.ios});
  final Assistant a;
  final bool chosen, ios;

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final theme = Theme.of(context);
    final connected = app.connectedApps.any((c) => c.assistant == a);
    final builtIn = a == Assistant.gemini && !ios || a == Assistant.siri && ios;
    final status = connected ? 'Connected'
        : builtIn ? 'Built into this phone'
        : switch (a) {
            Assistant.siri => 'For iPhone',
            Assistant.gemini => 'For Android',
            _ => 'Not connected',
          };
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: chosen ? theme.colorScheme.primary : theme.colorScheme.outlineVariant, width: chosen ? 2 : 1)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        RadioListTile<Assistant>(
          value: a, title: Text(a.label, style: theme.textTheme.titleMedium), subtitle: Text(status),
          secondary: connected || builtIn ? Icon(Icons.check_circle, color: theme.colorScheme.primary, semanticLabel: 'Ready') : null,
        ),
        if (chosen)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
              switch (a) {
                Assistant.gemini => Text(ios ? 'Gemini works with CartCrew on Android phones. On iPhone, pick another assistant.' : 'Say "Add milk to CartCrew" or "What do I need at Costco in CartCrew?". Nothing else to set up.'),
                Assistant.siri => Text(ios ? 'Say "Hey Siri, add to CartCrew" or "Check CartCrew stock". Nothing else to set up.' : 'Siri works with CartCrew on iPhone. On this phone, pick another assistant.'),
                Assistant.chatgpt || Assistant.claude || Assistant.other => Text('1. Copy the CartCrew address.\n2. In ${a == Assistant.other ? 'your assistant' : a.label}, open Settings, then Connectors, and add a custom connector.\n3. Paste the address and sign in with your phone number or Google.'),
              },
              if (a.usesServer)
                FilledButton.icon(
                  onPressed: () {
                    unawaited(Clipboard.setData(const ClipboardData(text: mcpServerUrl)));
                    showMessage(context, 'Address copied');
                  },
                  icon: const Icon(Icons.copy), label: const Text('Copy CartCrew address'),
                ),
            ]),
          ),
      ]),
    );
  }
}
