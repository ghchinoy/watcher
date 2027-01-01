import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:macos_ui/macos_ui.dart';

/// Accessible leading toolbar button that toggles the navigation sidebar,
/// exposing a VoiceOver label, tooltip, and >= 24×24pt hit target.
class SidebarToggleButton extends StatelessWidget {
  const SidebarToggleButton({super.key});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Toggle Sidebar',
      child: MacosTooltip(
        message: 'Toggle Sidebar (⌃⌘S)',
        useMousePosition: false,
        child: MacosIconButton(
          icon: const MacosIcon(CupertinoIcons.sidebar_left),
          boxConstraints: const BoxConstraints(minWidth: 24, minHeight: 24),
          onPressed: () {
            MacosWindowScope.maybeOf(context)?.toggleSidebar();
          },
        ),
      ),
    );
  }
}
