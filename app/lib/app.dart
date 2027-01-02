import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'data/app_state.dart';
import 'ui/family.dart';
import 'ui/onboarding.dart';
import 'ui/quick_add.dart';
import 'ui/sign_in.dart';
import 'ui/stock_and_search.dart';
import 'ui/stores_tab.dart';
import 'ui/theme.dart';
import 'ui/voice.dart';
import 'ui/welcome.dart';

class CartCrewApp extends StatefulWidget {
  const CartCrewApp({super.key, required this.state});
  final AppState state;
  @override
  State<CartCrewApp> createState() => _CartCrewAppState();
}

class _CartCrewAppState extends State<CartCrewApp> {
  final _nav = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  late final StreamSubscription<String> _messages;
  late String _place = _where;
  late final AppLifecycleListener _hidden;

  String get _where => '${widget.state.uid}/${widget.state.profile?.householdId}';

  /// Signing out, joining or leaving closes whatever screen was open on top of the old home.
  void _moved() {
    if (_where == _place) return;
    _place = _where;
    _nav.currentState?.popUntil((r) => r.isFirst);
  }

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_moved);
    _hidden = AppLifecycleListener(onHide: widget.state.finishDeletes);
    _messages = widget.state.messages.listen((m) => _messenger.currentState?..hideCurrentSnackBar()..showSnackBar(SnackBar(content: Text(m))));
  }

  @override
  void dispose() {
    widget.state.removeListener(_moved);
    _hidden.dispose();
    unawaited(_messages.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppScope(
    state: widget.state,
    child: MaterialApp(
      title: 'CartCrew', debugShowCheckedModeBanner: false,
      theme: cartTheme(Brightness.light), darkTheme: cartTheme(Brightness.dark),
      navigatorKey: _nav, scaffoldMessengerKey: _messenger, home: const _Gate(),
    ),
  );
}

class _Gate extends StatefulWidget {
  const _Gate();
  @override
  State<_Gate> createState() => _GateState();
}

/// Every start opens with the welcome page. Signed in, it closes by itself after [_greeting].
class _GateState extends State<_Gate> {
  static const _greeting = Duration(seconds: 2);
  bool _greeted = false, _done = false;
  late final Timer _timer = Timer(_greeting, () => setState(() => _greeted = true));

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), newcomer = app.started && app.account == null;
    // A slow connection keeps the welcome page a little longer, instead of an empty screen.
    _done = _done || (_greeted && !newcomer && (app.profile != null || app.failed));
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300),
      child: _done ? _home(app) : WelcomeScreen(onStart: newcomer ? () => setState(() => _done = true) : null),
    );
  }

  Widget _home(AppState app) {
    if (app.started && app.account == null) return const SignInScreen();
    final profile = app.profile;
    if (profile == null) {
      return Scaffold(
        body: Center(
          child: app.failed
              ? FilledButton(onPressed: app.retry, child: const Text("Couldn't connect. Try again"))
              : const CircularProgressIndicator(semanticsLabel: 'Opening CartCrew'),
        ),
      );
    }
    if (app.askFirst) return const PermissionsScreen();
    if (profile.householdId != null) return const HomeShell();
    if (profile.displayName.isEmpty) return const NameScreen();
    if (app.account!.phone == null && !app.phoneSkipped) return const LinkPhoneScreen();
    return const HomeSetupScreen();
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final app = AppState.of(context), home = app.household;
    void push(Widget screen) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));
    return Scaffold(
      appBar: AppBar(
        title: InkWell(
          onTap: home == null ? null : () => openHomes(context),
          child: Semantics(
            button: true, hint: 'Switch or add a home',
            child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: Column(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: Text(home?.name ?? '', maxLines: 1, overflow: TextOverflow.ellipsis)),
            if (home != null) const Icon(Icons.arrow_drop_down),
          ]),
          if (home != null)
            Row(spacing: 2, children: [
              Icon(Icons.location_on_outlined, size: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
              Text(home.postalCode, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ]),
            ])),
          ),
        ),
        actions: [
          IconButton(
            tooltip: app.hasUnread ? 'Activity, new updates' : 'Activity', icon: Badge(isLabelVisible: app.hasUnread, child: const Icon(Icons.notifications_outlined)),
            onPressed: () {
              app.markActivitySeen();
              push(const ActivityScreen());
            },
          ),
          IconButton(tooltip: 'Search', icon: const Icon(Icons.search), onPressed: () => push(const SearchScreen())),
          IconButton(tooltip: 'Account', icon: const Icon(Icons.account_circle_outlined), onPressed: () => push(const AccountScreen())),
        ],
      ),
      body: [StoresTab(openStock: () => setState(() => _tab = 1)), const StockTab(), const FamilyTab()][_tab],
      floatingActionButton: _tab == 2 || app.lists == null
          ? null
          : Row(mainAxisSize: MainAxisSize.min, spacing: 12, children: [
              FloatingActionButton(heroTag: 'mic', tooltip: 'Add by voice', backgroundColor: Theme.of(context).colorScheme.primary, foregroundColor: Theme.of(context).colorScheme.onPrimary, onPressed: () => openVoiceSheet(context), child: const Icon(Icons.mic)),
              FloatingActionButton.extended(heroTag: 'add', onPressed: () => openItemSheet(context), icon: const Icon(Icons.add), label: const Text('Add item')),
            ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab, onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.storefront_outlined), selectedIcon: Icon(Icons.storefront), label: 'Stores'),
          NavigationDestination(icon: Icon(Icons.kitchen_outlined), selectedIcon: Icon(Icons.kitchen), label: 'Home Stock'),
          NavigationDestination(icon: Icon(Icons.group_outlined), selectedIcon: Icon(Icons.group), label: 'Family'),
        ],
      ),
    );
  }
}
