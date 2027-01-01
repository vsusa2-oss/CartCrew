import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../data/parse_items.dart';
import '../data/services.dart';
import 'quick_add.dart';
import 'widgets.dart';

/// Speak, type or paste a list, a dish or a thing, check what was understood, then add it all at once.
Future<void> openVoiceSheet(BuildContext context, {String? text}) => showModalBottomSheet<void>(
  context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => _VoiceSheet(text: text),
);

typedef _Row = ({String name, String? qty, String? notes, String? dish, Category category, String? storeId, String? newStore, List<LikelyStore> likely});

class _VoiceSheet extends StatefulWidget {
  const _VoiceSheet({this.text});
  final String? text;
  @override
  State<_VoiceSheet> createState() => _VoiceSheetState();
}

class _VoiceSheetState extends State<_VoiceSheet> {
  late final _text = TextEditingController(text: widget.text);
  final _speech = SpeechToText();
  bool _listening = false, _looking = false;
  String? _problem, _note, _unchecked;
  Timer? _pause;

  /// The server's answer, and the exact text it answers. Other text falls back to what the phone can work out.
  ({String text, Plan plan})? _plan;
  final _left = <String>{};
  final _stores = <String, String>{};

  @override
  void initState() {
    super.initState();
    if (_text.text.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _lookUp());
  }

  Future<void> _listen() async {
    if (_listening) return _speech.stop();
    try {
      final ok = await _speech.initialize();
      // Set here because initialize keeps the first listeners it was ever given.
      _speech
        ..statusListener = ((s) => mounted ? setState(() => _listening = s == 'listening') : null)
        ..errorListener = ((_) => mounted ? setState(() => _problem = "Didn't catch that. Tap the mic to try again, or type below.") : null);
      if (!mounted) return;
      if (!ok) return setState(() => _problem = "The mic isn't available. Type or paste your list instead.");
      setState(() => _problem = null);
      // Browsers report a long sentence in pieces that the plugin glues together without spaces, so there it listens for one phrase at a time.
      await _speech.listen(listenOptions: SpeechListenOptions(partialResults: !kIsWeb, localeId: AppState.read(context).speechLanguage), onResult: (r) {
        if (!mounted || r.recognizedWords == _text.text) return;
        _text.text = r.recognizedWords;
        _changed();
      });
    } catch (_) {
      if (mounted) setState(() => _problem = "The mic isn't available. Type or paste your list instead.");
    }
  }

  /// Looks things up once the person pauses, so half a sentence isn't sent.
  void _changed() {
    _pause?.cancel();
    _pause = Timer(const Duration(milliseconds: 1500), _lookUp);
    setState(() => _note = null);
  }

  Future<void> _lookUp() async {
    _pause?.cancel();
    if (!mounted) return;
    final app = AppState.read(context), asked = _text.text;
    if (!_checkable(app) || _plan?.text == asked) return;
    setState(() => _looking = true);
    Plan? plan;
    String? note;
    try {
      plan = await app.api.planItems(asked);
    } on AppError catch (e) {
      note = '${e.message} You can still add what you wrote.';
    }
    if (!mounted || _text.text != asked) return; // A newer lookup is on its way.
    setState(() {
      _looking = false;
      _note = note;
      if (plan == null) {
        _unchecked = asked;
        return;
      }
      _plan = (text: asked, plan: plan);
      _left.clear();
      _stores.clear();
      // For a dish, leave out what the home already has or is already going to buy.
      _left.addAll([for (final i in plan.items) if (i.dish != null && _have(app, i.name) != null) i.name]);
    });
  }

  bool _checkable(AppState app) => app.online && _text.text.trim().length >= 3 && _text.text.length <= 1000 && _unchecked != _text.text;

  String? _have(AppState app, String name) =>
      app.listed(name).firstOrNull != null ? 'already on the list for ${app.storeName(app.listed(name).first.storeId)}'
      : app.atHome(name) != null ? 'already in stock at home' : null;

  @override
  void dispose() {
    _pause?.cancel();
    _speech.cancel();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context);
    final theme = Theme.of(context);
    final planned = _plan?.text == _text.text;
    final List<_Row> found = planned
        ? [for (final i in _plan!.plan.items) (name: i.name, qty: i.qty, notes: i.notes, dish: i.dish, category: i.category, storeId: null, newStore: i.newStore, likely: i.stores)]
        : [for (final i in parseItems(_text.text, app.localStores)) (name: i.name, qty: i.qty, notes: i.notes, dish: null, category: guessCategory(i.name), storeId: i.storeId, newStore: i.newStore, likely: const <LikelyStore>[])];
    final waiting = !planned && _checkable(app);
    final question = planned ? _plan!.plan.question : null;
    final chosen = found.where((i) => !_left.contains(i.name)).toList();
    final dishes = found.map((i) => i.dish).nonNulls.toSet();
    String storeName(_Row i) => _stores[i.name] != null ? app.storeName(_stores[i.name]!) : i.newStore ?? i.likely.firstOrNull?.name ?? app.storeName(i.storeId ?? anyStoreId);

    Future<void> add() async {
      final keep = await askWhereListed(context, {for (final i in chosen) i.name: _stores[i.name] ?? (i.newStore != null ? null : i.likely.isEmpty ? i.storeId ?? anyStoreId : i.likely.first.id)});
      if (keep == null || !context.mounted) return;
      final made = <String, String>{}; // Several items can go to one store that is new to the home.
      String storeOf(_Row i) {
        if (keep[i.name] ?? _stores[i.name] case final id?) return id;
        if (i.newStore case final name?) return made.putIfAbsent(storeKey(name), () => app.lists!.addCustomStore(name, app.country, app.stores));
        final s = i.likely.firstOrNull;
        if (s == null) return i.storeId ?? anyStoreId;
        return s.id ?? made.putIfAbsent(s.nearby!.placeId, () => app.lists!.addNearbyStore(s.nearby!, app.stores));
      }

      final undo = [
        for (final i in chosen)
          app.addItem(name: i.name, storeId: storeOf(i), category: i.category, qty: i.qty, notes: [?i.notes, if (i.dish != null) 'For ${i.dish}'].join(', ').nullIfEmpty),
      ];
      final added = undo.nonNulls.toList(), already = undo.length - added.length;
      final message = [
        if (added.isNotEmpty) chosen.length == 1 ? 'Added ${chosen.first.name}' : 'Added ${added.length} ${added.length == 1 ? 'item' : 'items'}',
        if (already > 0) '${chosen.length == 1 ? '${chosen.first.name} was' : '$already ${already == 1 ? 'was' : 'were'}'} already on the list, so your name was added',
      ].join('. ');
      added.isEmpty ? showMessage(context, message) : showUndo(context, message, () => [for (final u in added) u()]);
      Navigator.pop(context);
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
        Text('Say a dish or what you need', style: theme.textTheme.titleLarge),
        Center(
          child: IconButton.filled(
            tooltip: _listening ? 'Stop listening' : 'Start listening', iconSize: 36, padding: const EdgeInsets.all(20),
            style: IconButton.styleFrom(backgroundColor: _listening ? theme.colorScheme.error : null),
            onPressed: _listen, icon: Icon(_listening ? Icons.stop : Icons.mic),
          ),
        ),
        Text(_problem ?? (_listening ? 'Listening… pause when you are done' : 'Try "butter chicken", "denim jacket" or "eggs at HEB"'), textAlign: TextAlign.center),
        DropdownButtonFormField<String?>(
          initialValue: app.speechLanguage, decoration: const InputDecoration(labelText: 'I speak'),
          items: const [
            DropdownMenuItem(value: null, child: Text("My phone's language")), DropdownMenuItem(value: 'en-US', child: Text('English (US)')), DropdownMenuItem(value: 'en-GB', child: Text('English (UK)')),
            DropdownMenuItem(value: 'en-IN', child: Text('English (India)')), DropdownMenuItem(value: 'hi-IN', child: Text('हिन्दी (Hindi)')),
          ],
          onChanged: app.saveSpeechLanguage,
        ),
        TextField(controller: _text, minLines: 2, maxLines: 6, maxLength: 3000, decoration: const InputDecoration(labelText: 'Your list', counterText: '', alignLabelWithHint: true), onChanged: (_) => _changed()),
        if (_looking) Semantics(liveRegion: true, child: const Column(spacing: 8, children: [LinearProgressIndicator(), Text('Finding ingredients and likely stores…')])),
        if (_note != null) Semantics(liveRegion: true, child: Text(_note!)),
        if (question != null)
          Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: theme.colorScheme.secondaryContainer, borderRadius: BorderRadius.circular(12)),
              child: Row(spacing: 10, children: [
                Icon(Icons.help_outline, color: theme.colorScheme.onSecondaryContainer),
                Expanded(child: Text(question, style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSecondaryContainer))),
              ]),
            ),
          ),
        if (found.isNotEmpty && !waiting)
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(dishes.isEmpty ? 'Check before adding' : 'To make ${dishes.join(' and ')}', style: theme.textTheme.titleMedium),
            if (planned) Text('Untick what you have. Stores are our best guess, not live stock.', style: theme.textTheme.bodySmall),
          ]),
        for (final i in waiting ? const <_Row>[] : found)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading, value: !_left.contains(i.name),
            onChanged: (v) => setState(() => v! ? _left.remove(i.name) : _left.add(i.name)),
            title: Text([i.name, ?i.qty].join(', ')),
            subtitle: Text([
              ?i.notes, ?_have(app, i.name),
              if (i.likely.isNotEmpty) 'Likely at ${i.likely.map((s) => s.distanceMeters == null ? s.name : '${s.name} (${app.country.distance(s.distanceMeters!)})').join(', ')}',
            ].join(' · ')),
            secondary: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: TextButton(
                onPressed: () async {
                  final id = await pickStore(context);
                  if (id != null && mounted) setState(() => _stores[i.name] = id);
                },
                child: Text(storeName(i), maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, semanticsLabel: '${storeName(i)}, change store for ${i.name}'),
              ),
            ),
          ),
        if (found.any((i) => i.likely.any((s) => s.nearby?.source == 'osm'))) Text('Store data © OpenStreetMap contributors', style: theme.textTheme.bodySmall),
        if (waiting)
          FilledButton(onPressed: _looking ? null : _lookUp, child: Text(_looking ? 'Checking…' : 'Check my list'))
        else
          FilledButton(onPressed: chosen.isEmpty ? null : add, child: Text(chosen.length < 2 ? 'Add to list' : 'Add ${chosen.length} items')),
      ]),
    );
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}
