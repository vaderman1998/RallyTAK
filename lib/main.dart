import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app_state.dart';
import 'core/map/tile_store.dart';
import 'core/settings.dart';
import 'ui/chat_screen.dart';
import 'ui/contacts_screen.dart';
import 'ui/exit_dialog.dart';
import 'ui/map_screen.dart';
import 'ui/more_screen.dart';
import 'ui/settings_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  final tiles = await TileStore.open();
  final app = AppState(settings, tiles);
  await app.start();
  runApp(RallyTakApp(app: app));
}

class RallyTakApp extends StatelessWidget {
  const RallyTakApp({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF4FC3F7);
    final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.dark).copyWith(
      surface: const Color(0xFF12161A),
      primary: accent,
    );
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<Settings>.value(value: app.settings),
      ],
      child: MaterialApp(
        title: 'RallyTAK',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: scheme,
          scaffoldBackgroundColor: const Color(0xFF0C0F12),
          useMaterial3: true,
          appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF12161A), scrolledUnderElevation: 0),
          navigationBarTheme: const NavigationBarThemeData(backgroundColor: Color(0xFF12161A), height: 64),
        ),
        home: const HomeShell(),
      ),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => HomeShellState();
}

class HomeShellState extends State<HomeShell> {
  int _tab = 0;
  final GlobalKey<MapScreenState> _mapKey = GlobalKey<MapScreenState>();

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    app.onShowOnMap = showOnMap;
    app.notice.addListener(_showNotice);
  }

  /// Tells the user about something that happened in the background, such
  /// as a data package arriving.
  void _showNotice() {
    final app = context.read<AppState>();
    final text = app.notice.value;
    if (text == null || !mounted) return;
    app.notice.value = null;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 6)));
  }

  /// Switches to the map and centres it on a point.
  void showOnMap(double lat, double lon) {
    if (!mounted) return;
    setState(() => _tab = 0);
    WidgetsBinding.instance.addPostFrameCallback((_) => _mapKey.currentState?.goTo(lat, lon));
  }

  @override
  Widget build(BuildContext context) {
    final unread = context.select<AppState, int>((a) => a.totalUnread);
    final contactCount = context.select<AppState, int>((a) => a.contacts.length);
    final canExit = context.read<AppState>().canExit;
    return PopScope(
      // The back button on the first screen asks before closing the app.
      canPop: !canExit,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) confirmExit(context);
      },
      child: _shell(unread, contactCount),
    );
  }

  Widget _shell(int unread, int contactCount) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          MapScreen(key: _mapKey),
          ContactsScreen(onShowOnMap: showOnMap),
          const ChatScreen(),
          const MoreScreen(),
          const SettingsScreen(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          const NavigationDestination(icon: Icon(Icons.map_outlined), selectedIcon: Icon(Icons.map), label: 'Map'),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: contactCount > 0,
              label: Text('$contactCount'),
              backgroundColor: const Color(0xFF37474F),
              textColor: Colors.white,
              child: const Icon(Icons.groups_outlined),
            ),
            selectedIcon: const Icon(Icons.groups),
            label: 'Team',
          ),
          NavigationDestination(
            icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.chat_outlined)),
            selectedIcon: const Icon(Icons.chat),
            label: 'Chat',
          ),
          const NavigationDestination(icon: Icon(Icons.apps_outlined), selectedIcon: Icon(Icons.apps), label: 'More'),
          const NavigationDestination(
              icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}
