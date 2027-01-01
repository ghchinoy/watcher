import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:macos_ui/macos_ui.dart';
import 'state/app_state.dart';
import 'router.dart';
import 'widgets/create_issue_modal.dart';
import 'widgets/planner_modal.dart';
import 'widgets/settings_modal.dart';
import 'widgets/command_palette.dart';

final appState = AppState();

Future<void> _configureMacosWindowUtils() async {
  const config = MacosWindowUtilsConfig();
  await config.apply();
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _configureMacosWindowUtils();

  runApp(const WatcherApp());
}

/// Snapshot of the minimal state that affects Menu Bar enablement/labels so
/// [PlatformMenuBar] only refreshes when one of these booleans flips, while
/// keeping [MacosApp.router] in a `const` child that never rebuilds.
class _MenuBarSnapshot {
  final bool hasProject;
  final bool showClosedInTree;

  const _MenuBarSnapshot({
    required this.hasProject,
    required this.showClosedInTree,
  });

  @override
  bool operator ==(Object other) =>
      other is _MenuBarSnapshot &&
      other.hasProject == hasProject &&
      other.showClosedInTree == showClosedInTree;

  @override
  int get hashCode => Object.hash(hasProject, showClosedInTree);
}

class WatcherApp extends StatefulWidget {
  const WatcherApp({super.key});

  @override
  State<WatcherApp> createState() => _WatcherAppState();
}

class _WatcherAppState extends State<WatcherApp> {
  late final ValueNotifier<_MenuBarSnapshot> _menuSnapshot;

  @override
  void initState() {
    super.initState();
    _menuSnapshot = ValueNotifier<_MenuBarSnapshot>(_currentSnapshot());
    appState.addListener(_syncMenuSnapshot);
  }

  @override
  void dispose() {
    appState.removeListener(_syncMenuSnapshot);
    _menuSnapshot.dispose();
    super.dispose();
  }

  _MenuBarSnapshot _currentSnapshot() => _MenuBarSnapshot(
    hasProject: appState.selectedProject != null,
    showClosedInTree: appState.showClosedInTree,
  );

  void _syncMenuSnapshot() {
    final next = _currentSnapshot();
    if (_menuSnapshot.value != next) {
      _menuSnapshot.value = next;
    }
  }

  BuildContext? get _rootContext =>
      appRouter.routerDelegate.navigatorKey.currentContext;

  BuildContext? get _shellContext => shellNavigatorKey.currentContext;

  void _invokeFocusedIntent(Intent intent) {
    final focusedContext = FocusManager.instance.primaryFocus?.context;
    if (focusedContext == null) return;
    Actions.maybeInvoke(focusedContext, intent);
  }

  Future<void> _addProject() async {
    final directoryPath = await getDirectoryPath();
    if (directoryPath != null) {
      await appState.addProject(directoryPath);
      appRouter.go('/');
    }
  }

  void _showCreateIssue() {
    final context = _rootContext;
    if (context == null || appState.selectedProject == null) return;
    showMacosSheet<void>(
      context: context,
      builder: (context) => CreateIssueModal(appState: appState),
    );
  }

  void _showPlanner() {
    final context = _rootContext;
    final project = appState.selectedProject;
    if (context == null || project == null) return;
    showMacosSheet<void>(
      context: context,
      builder: (context) => PlannerModal(project: project, appState: appState),
    );
  }

  void _showCommandPalette() {
    final context = _rootContext;
    if (context == null || appState.selectedProject == null) return;
    CommandPalette.show(context);
  }

  void _showSettings() {
    final context = _rootContext;
    if (context != null) SettingsModal.show(context);
  }

  void _toggleSidebar() {
    final context = _shellContext ?? _rootContext;
    if (context == null) return;
    MacosWindowScope.maybeOf(context)?.toggleSidebar();
  }

  void _toggleInspector() {
    final context = _shellContext ?? _rootContext;
    if (context == null) return;
    MacosWindowScope.maybeOf(context)?.toggleEndSidebar();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<_MenuBarSnapshot>(
      valueListenable: _menuSnapshot,
      child: _WatcherAppShell(
        onOpenSettings: _showSettings,
        onOpenSearch: _showCommandPalette,
      ),
      builder: (context, menuState, appShell) {
        final hasProject = menuState.hasProject;
        return PlatformMenuBar(
          menus: [
            PlatformMenu(
              label: 'Watcher',
              menus: [
                PlatformMenuItemGroup(
                  members: [
                    if (PlatformProvidedMenuItem.hasMenu(
                      PlatformProvidedMenuItemType.about,
                    ))
                      const PlatformProvidedMenuItem(
                        type: PlatformProvidedMenuItemType.about,
                      ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Settings…',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.comma,
                        meta: true,
                      ),
                      onSelected: _showSettings,
                    ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    if (PlatformProvidedMenuItem.hasMenu(
                      PlatformProvidedMenuItemType.servicesSubmenu,
                    ))
                      const PlatformProvidedMenuItem(
                        type: PlatformProvidedMenuItemType.servicesSubmenu,
                      ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    if (PlatformProvidedMenuItem.hasMenu(
                      PlatformProvidedMenuItemType.hide,
                    ))
                      const PlatformProvidedMenuItem(
                        type: PlatformProvidedMenuItemType.hide,
                      ),
                    if (PlatformProvidedMenuItem.hasMenu(
                      PlatformProvidedMenuItemType.hideOtherApplications,
                    ))
                      const PlatformProvidedMenuItem(
                        type:
                            PlatformProvidedMenuItemType.hideOtherApplications,
                      ),
                    if (PlatformProvidedMenuItem.hasMenu(
                      PlatformProvidedMenuItemType.showAllApplications,
                    ))
                      const PlatformProvidedMenuItem(
                        type: PlatformProvidedMenuItemType.showAllApplications,
                      ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    if (PlatformProvidedMenuItem.hasMenu(
                      PlatformProvidedMenuItemType.quit,
                    ))
                      const PlatformProvidedMenuItem(
                        type: PlatformProvidedMenuItemType.quit,
                      ),
                  ],
                ),
              ],
            ),
            PlatformMenu(
              label: 'File',
              menus: [
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Add Project…',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyO,
                        meta: true,
                      ),
                      onSelected: _addProject,
                    ),
                    PlatformMenuItem(
                      label: 'New Issue…',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyN,
                        meta: true,
                      ),
                      onSelected: hasProject ? _showCreateIssue : null,
                    ),
                    PlatformMenuItem(
                      label: 'AI Planner…',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyP,
                        meta: true,
                        shift: true,
                      ),
                      onSelected: hasProject ? _showPlanner : null,
                    ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Refresh Project',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyR,
                        meta: true,
                      ),
                      onSelected: hasProject
                          ? appState.refreshActiveProject
                          : null,
                    ),
                  ],
                ),
              ],
            ),
            PlatformMenu(
              label: 'Edit',
              menus: [
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Undo',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyZ,
                        meta: true,
                      ),
                      onSelected: () => _invokeFocusedIntent(
                        const UndoTextIntent(SelectionChangedCause.keyboard),
                      ),
                    ),
                    PlatformMenuItem(
                      label: 'Redo',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyZ,
                        meta: true,
                        shift: true,
                      ),
                      onSelected: () => _invokeFocusedIntent(
                        const RedoTextIntent(SelectionChangedCause.keyboard),
                      ),
                    ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Cut',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyX,
                        meta: true,
                      ),
                      onSelected: () => _invokeFocusedIntent(
                        CopySelectionTextIntent.cut(
                          SelectionChangedCause.keyboard,
                        ),
                      ),
                    ),
                    PlatformMenuItem(
                      label: 'Copy',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyC,
                        meta: true,
                      ),
                      onSelected: () =>
                          _invokeFocusedIntent(CopySelectionTextIntent.copy),
                    ),
                    PlatformMenuItem(
                      label: 'Paste',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyV,
                        meta: true,
                      ),
                      onSelected: () => _invokeFocusedIntent(
                        const PasteTextIntent(SelectionChangedCause.keyboard),
                      ),
                    ),
                    PlatformMenuItem(
                      label: 'Select All',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyA,
                        meta: true,
                      ),
                      onSelected: () => _invokeFocusedIntent(
                        const SelectAllTextIntent(
                          SelectionChangedCause.keyboard,
                        ),
                      ),
                    ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Find / Command Palette…',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyK,
                        meta: true,
                      ),
                      onSelected: hasProject ? _showCommandPalette : null,
                    ),
                  ],
                ),
              ],
            ),
            PlatformMenu(
              label: 'View',
              menus: [
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Dashboard',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.digit1,
                        meta: true,
                      ),
                      onSelected: hasProject ? () => appRouter.go('/') : null,
                    ),
                    PlatformMenuItem(
                      label: 'Tree View',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.digit2,
                        meta: true,
                      ),
                      onSelected: hasProject
                          ? () => appRouter.go('/tree')
                          : null,
                    ),
                    PlatformMenuItem(
                      label: 'Kanban Board',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.digit3,
                        meta: true,
                      ),
                      onSelected: hasProject
                          ? () => appRouter.go('/kanban')
                          : null,
                    ),
                    PlatformMenuItem(
                      label: 'Ready Queue',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.digit4,
                        meta: true,
                      ),
                      onSelected: hasProject
                          ? () => appRouter.go('/ready')
                          : null,
                    ),
                    PlatformMenuItem(
                      label: 'Blocked Issues',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.digit5,
                        meta: true,
                      ),
                      onSelected: hasProject
                          ? () => appRouter.go('/blocked')
                          : null,
                    ),
                    PlatformMenuItem(
                      label: 'Dependency Graph',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.digit6,
                        meta: true,
                      ),
                      onSelected: hasProject
                          ? () => appRouter.go('/graph')
                          : null,
                    ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: menuState.showClosedInTree
                          ? 'Hide Closed Issues in Tree'
                          : 'Show Closed Issues in Tree',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyH,
                        meta: true,
                        shift: true,
                      ),
                      onSelected: hasProject
                          ? appState.toggleShowClosedInTree
                          : null,
                    ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Toggle Sidebar',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyS,
                        meta: true,
                        control: true,
                      ),
                      onSelected: _toggleSidebar,
                    ),
                    PlatformMenuItem(
                      label: 'Toggle Inspector',
                      shortcut: const SingleActivator(
                        LogicalKeyboardKey.keyI,
                        meta: true,
                        alt: true,
                      ),
                      onSelected: _toggleInspector,
                    ),
                  ],
                ),
                PlatformMenuItemGroup(
                  members: [
                    if (PlatformProvidedMenuItem.hasMenu(
                      PlatformProvidedMenuItemType.toggleFullScreen,
                    ))
                      const PlatformProvidedMenuItem(
                        type: PlatformProvidedMenuItemType.toggleFullScreen,
                      ),
                  ],
                ),
              ],
            ),
            PlatformMenu(
              label: 'Window',
              menus: [
                if (PlatformProvidedMenuItem.hasMenu(
                  PlatformProvidedMenuItemType.minimizeWindow,
                ))
                  const PlatformProvidedMenuItem(
                    type: PlatformProvidedMenuItemType.minimizeWindow,
                  ),
                if (PlatformProvidedMenuItem.hasMenu(
                  PlatformProvidedMenuItemType.zoomWindow,
                ))
                  const PlatformProvidedMenuItem(
                    type: PlatformProvidedMenuItemType.zoomWindow,
                  ),
                if (PlatformProvidedMenuItem.hasMenu(
                  PlatformProvidedMenuItemType.arrangeWindowsInFront,
                ))
                  const PlatformProvidedMenuItem(
                    type: PlatformProvidedMenuItemType.arrangeWindowsInFront,
                  ),
              ],
            ),
            PlatformMenu(
              label: 'Help',
              menus: [
                PlatformMenuItemGroup(
                  members: [
                    PlatformMenuItem(
                      label: 'Watcher Help',
                      onSelected: null, // placeholder — no help URL yet
                    ),
                  ],
                ),
              ],
            ),
          ],
          child: appShell!,
        );
      },
    );
  }
}

class _WatcherAppShell extends StatelessWidget {
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenSearch;

  const _WatcherAppShell({
    required this.onOpenSettings,
    required this.onOpenSearch,
  });

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.comma, meta: true):
            const _OpenSettingsIntent(),
        const SingleActivator(LogicalKeyboardKey.keyP, meta: true):
            const _OpenSearchIntent(),
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            const _OpenSearchIntent(),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            const _OpenSearchIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _OpenSettingsIntent: CallbackAction<_OpenSettingsIntent>(
            onInvoke: (intent) {
              onOpenSettings();
              return null;
            },
          ),
          _OpenSearchIntent: CallbackAction<_OpenSearchIntent>(
            onInvoke: (intent) {
              onOpenSearch();
              return null;
            },
          ),
        },
        child: MacosApp.router(
          title: 'Beads Watcher',
          theme: MacosThemeData.light(),
          darkTheme: MacosThemeData.dark(),
          routerConfig: appRouter,
        ),
      ),
    );
  }
}

class _OpenSettingsIntent extends Intent {
  const _OpenSettingsIntent();
}

class _OpenSearchIntent extends Intent {
  const _OpenSearchIntent();
}
