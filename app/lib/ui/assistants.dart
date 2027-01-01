import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/services.dart';
import 'voice.dart';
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
          Card(
            child: ListTile(
              leading: const Icon(Icons.mic), title: const Text('CartCrew mic'), subtitle: const Text('Ready for everyone. Nothing to connect: say a dish or "paneer at Costco".'),
              trailing: Icon(Icons.check_circle, color: Theme.of(context).colorScheme.primary, semanticLabel: 'Ready'), onTap: () => openVoiceSheet(context),
            ),
          ),
          const SizedBox(height: 16),
          Text('Or use your own assistant', style: text.titleMedium),
          const Text('Pick one. You can change it or connect more at any time. Each person at home connects their own.'),
          const SizedBox(height: 16),
          for (final a in Assistant.values) Padding(padding: const EdgeInsets.only(bottom: 10), child: _AssistantCard(a, chosen: a == chosen)),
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

/// Where each assistant adds a connection, and what is left to tap there. Claude documents its prefilled link;
/// Gemini's is not in Google's help, so the address is copied too. Checked in January 2027.
({Uri? page, List<String> steps, String? note}) _setup(Assistant a) => switch (a) {
  Assistant.gemini => (
    page: Uri.https('gemini.google.com', '/customize/connectors', {'mcp_url': mcpServerUrl}),
    steps: const [
      'Tap Connect Gemini. Gemini opens with CartCrew filled in. If the box is empty, paste: we copied the address for you.',
      'Tap Next, accept, and tap Connect.',
      'Sign in to CartCrew and tap Allow.',
      'In the Gemini app, type @, pick CartCrew, and say what you need.',
    ],
    note: 'For adults in the US, in English, with a personal Google account. If Gemini asks about every action, open CartCrew in its Connected Apps and choose Always allow.',
  ),
  Assistant.claude => (
    page: Uri.https('claude.ai', '/customize/connectors', {'modal': 'add-custom-connector', 'connectorName': 'CartCrew', 'connectorUrl': mcpServerUrl}),
    steps: const [
      'Tap Connect Claude. Claude opens with CartCrew filled in.',
      'Tap Continue, then Add, then Connect.',
      'Sign in to CartCrew and tap Allow.',
      'In any chat, say "add milk to CartCrew".',
    ],
    note: 'Works on every Claude plan. If Claude asks about every action, choose Always allow.',
  ),
  Assistant.chatgpt => (
    page: Uri.https('chatgpt.com', '/plugins'),
    steps: const [
      'On a computer, tap Connect ChatGPT. We copy the address for you.',
      'Tap the plus button, then "Add custom MCP server", and paste the address.',
      'Sign in to CartCrew and tap Allow.',
      'In a chat, type @ and pick CartCrew.',
    ],
    note: 'OpenAI lets ChatGPT change your list only on Business, Enterprise and Edu plans. On other plans, use Gemini or Claude.',
  ),
  Assistant.other => (
    page: null,
    steps: const ['Copy the CartCrew address.', 'In your assistant, look for "add a connector" and paste the address.', 'Sign in to CartCrew and tap Allow.'],
    note: null,
  ),
  Assistant.siri => (page: null, steps: const [], note: "Siri can't connect to CartCrew yet. For now, use the mic button in CartCrew, or connect Gemini or Claude, which work on iPhone too."),
};

class _AssistantCard extends StatelessWidget {
  const _AssistantCard(this.a, {required this.chosen});
  final Assistant a;
  final bool chosen;

  Future<void> _connect(BuildContext context, Uri? page) async {
    // Not awaited: browsers only open a page straight from a tap.
    unawaited(Clipboard.setData(ClipboardData(text: mcpServerUrl)));
    showMessage(context, 'CartCrew address copied');
    // The assistants' own apps can't add a connection, and this view keeps the link from opening them.
    if (page != null && !await launchUrl(page, mode: LaunchMode.inAppBrowserView) && context.mounted) showMessage(context, "Couldn't open ${page.host}. Open it in your browser.");
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final connected = AppState.of(context).connectedApps.any((c) => c.assistant == a);
    final (:page, :steps, :note) = _setup(a);
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: chosen ? theme.colorScheme.primary : theme.colorScheme.outlineVariant, width: chosen ? 2 : 1)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        RadioListTile<Assistant>(
          value: a, title: Text(a.label, style: theme.textTheme.titleMedium),
          subtitle: Text(connected ? 'Connected' : a == Assistant.siri ? 'Not available yet' : chosen ? 'Not connected' : 'Tap to connect'),
          secondary: connected ? Icon(Icons.check_circle, color: theme.colorScheme.primary, semanticLabel: 'Ready') : null,
        ),
        if (chosen)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
              for (final (n, step) in steps.indexed)
                Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 10, children: [Text('${n + 1}.', style: theme.textTheme.labelLarge), Expanded(child: Text(step))]),
              if (note != null) Text(note, style: theme.textTheme.bodySmall),
              if (steps.isNotEmpty) ...[
                if (page == null) SelectableText(mcpServerUrl, style: theme.textTheme.labelLarge),
                FilledButton.icon(
                  onPressed: () => _connect(context, page),
                  icon: Icon(page == null ? Icons.copy : Icons.open_in_new), label: Text(page == null ? 'Copy address' : connected ? 'Open ${a.label}' : 'Connect ${a.label}'),
                ),
              ],
            ]),
          ),
      ]),
    );
  }
}
