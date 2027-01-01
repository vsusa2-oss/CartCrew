import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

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
          const Text('Connect an assistant, then just ask it: "add the ingredients for butter chicken to CartCrew". You can connect more than one.'),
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

/// Where each assistant adds a connection, and the steps there. Checked against each company's help pages in January 2027.
({Uri? page, List<String> steps, String? note}) _setup(Assistant a) => switch (a) {
  Assistant.gemini => (
    page: Uri.https('gemini.google.com', '/app'),
    steps: const [
      'Tap the button below. It copies the CartCrew address and opens Gemini in your browser.',
      'In Gemini, open the menu, then Settings, then Connected Apps. On some accounts it is under Personal Intelligence.',
      'Tap "Add a custom app", paste the address, and tap Next.',
      'Sign in to CartCrew and tap Allow.',
      'In the Gemini app, type @, pick CartCrew, and say what you need.',
    ],
    note: 'Set it up in the browser, not in the Gemini app. Google offers this to adults in the US, in English, with a personal account.',
  ),
  Assistant.chatgpt => (
    page: Uri.https('chatgpt.com', '/plugins'),
    steps: const [
      'Tap the button below, best on a computer. It copies the CartCrew address and opens ChatGPT.',
      'Tap the plus button, then "Add custom MCP server".',
      'Name it CartCrew, paste the address, choose OAuth, and create it.',
      'Sign in to CartCrew and tap Allow.',
      'In a chat, type @ and pick CartCrew.',
    ],
    note: 'OpenAI lets ChatGPT change your list only on Business, Enterprise and Edu plans. On other plans, use Gemini or Claude.',
  ),
  Assistant.claude => (
    page: Uri.https('claude.ai', '/customize/connectors'),
    steps: const [
      'Tap the button below. It copies the CartCrew address and opens Claude in your browser.',
      'Tap Add, then "Add custom connector", and paste the address.',
      'Sign in to CartCrew and tap Allow.',
      'In a chat, on your phone too, tap plus, then Connectors, and turn CartCrew on.',
    ],
    note: 'Works on every Claude plan. The free plan allows one custom connector.',
  ),
  Assistant.other => (
    page: null,
    steps: const ['Copy the CartCrew address.', 'In your assistant, find where it adds a custom connector or MCP server, and paste the address.', 'Sign in to CartCrew and tap Allow.'],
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
                SelectableText(mcpServerUrl, style: theme.textTheme.labelLarge),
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
