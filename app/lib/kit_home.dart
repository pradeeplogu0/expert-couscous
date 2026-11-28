// The multi-tool shell: Watch (the original Watch Lab page), Desk (PhoneBox PC panel), Cameras (security view).
// Tabs are built the first time they are opened and then kept alive, so the Watch tab's BLE connection survives
// switching tabs, and PhoneBox is only polled while Desk or Cameras is on screen and the app is in the foreground.

import 'package:material_ui/material_ui.dart';

import 'camera_page.dart';
import 'desk_page.dart';
import 'phonebox/desk_controller.dart';

class KitHome extends StatefulWidget {
  const KitHome({super.key, required this.watch, this.desk});

  /// The Watch Lab page (kept as it was).
  final Widget watch;

  /// Injected in tests; created here otherwise.
  final DeskController? desk;

  @override
  State<KitHome> createState() => _KitHomeState();
}

class _KitHomeState extends State<KitHome> with WidgetsBindingObserver {
  late final DeskController _desk = widget.desk ?? DeskController();
  int _tab = 0;
  final Set<int> _opened = {0};
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (widget.desk == null) _desk.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncActive();
  }

  void _syncActive() => _desk.active = _foreground && _tab != 0;

  void _select(int i) {
    setState(() {
      _tab = i;
      _opened.add(i);
    });
    _syncActive();
  }

  @override
  Widget build(BuildContext context) {
    final pending = _desk.approvals.length;
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          widget.watch,
          _opened.contains(1) ? DeskPage(desk: _desk) : const SizedBox.shrink(),
          _opened.contains(2) ? CameraPage(desk: _desk) : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: ListenableBuilder(
        listenable: _desk,
        builder: (context, _) => NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: _select,
          backgroundColor: const Color(0xFF0E141B),
          indicatorColor: const Color(0xFF1F3A5F),
          destinations: [
            const NavigationDestination(
              icon: Icon(Icons.watch_outlined),
              selectedIcon: Icon(Icons.watch),
              label: 'Watch',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: pending > 0,
                label: Text('$pending'),
                child: const Icon(Icons.desktop_windows_outlined),
              ),
              selectedIcon: const Icon(Icons.desktop_windows),
              label: 'Desk',
            ),
            const NavigationDestination(
              icon: Icon(Icons.videocam_outlined),
              selectedIcon: Icon(Icons.videocam),
              label: 'Cameras',
            ),
          ],
        ),
      ),
    );
  }
}
