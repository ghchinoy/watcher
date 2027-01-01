import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:macos_ui/macos_ui.dart';
import '../utils/accessibility_utils.dart';

class ViewModeSegmentedControl extends StatelessWidget {
  final String currentRoute;

  /// Optional navigation callback for testing without a GoRouter ancestor.
  final void Function(String route)? onRouteSelected;

  const ViewModeSegmentedControl({
    super.key,
    required this.currentRoute,
    this.onRouteSelected,
  });

  static const _routes = <String>[
    '/',
    '/tree',
    '/kanban',
    '/ready',
    '/blocked',
    '/graph',
  ];

  int _getIndexFromRoute(String route) {
    final idx = _routes.indexOf(route);
    return idx == -1 ? 0 : idx;
  }

  void _onTabChanged(BuildContext context, int index) {
    final route = _routes[index];
    if (onRouteSelected != null) {
      onRouteSelected!(route);
    } else {
      context.go(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentIndex = _getIndexFromRoute(currentRoute);
    final theme = MacosTheme.of(context);
    final isDark = theme.brightness.isDark;
    final highContrast = isHighContrast(context);

    // Very subtle, translucent background for the entire control
    final backgroundColor = isDark
        ? MacosColors.white.withValues(alpha: highContrast ? 0.16 : 0.1)
        : MacosColors.black.withValues(alpha: highContrast ? 0.10 : 0.05);

    // Active item background
    final activeColor = isDark ? const Color(0xFF646669) : MacosColors.white;

    return Semantics(
      container: true,
      label: 'View Mode',
      child: Container(
        height: 24,
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(5.0),
          border: highContrast
              ? Border.all(
                  color: isDark
                      ? MacosColors.white.withValues(alpha: 0.45)
                      : MacosColors.black.withValues(alpha: 0.35),
                )
              : null,
        ),
        child: Padding(
          padding: const EdgeInsets.all(1.0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ViewModeSegment(
                icon: CupertinoIcons.square_grid_2x2,
                tooltip: 'Dashboard',
                isSelected: currentIndex == 0,
                activeColor: activeColor,
                highContrast: highContrast,
                onTap: () => _onTabChanged(context, 0),
              ),
              _buildDivider(isDark, currentIndex == 0 || currentIndex == 1),
              _ViewModeSegment(
                icon: CupertinoIcons.list_bullet_indent,
                tooltip: 'Tree View',
                isSelected: currentIndex == 1,
                activeColor: activeColor,
                highContrast: highContrast,
                onTap: () => _onTabChanged(context, 1),
              ),
              _buildDivider(isDark, currentIndex == 1 || currentIndex == 2),
              _ViewModeSegment(
                icon: CupertinoIcons.square_split_2x1,
                tooltip: 'Kanban Board',
                isSelected: currentIndex == 2,
                activeColor: activeColor,
                highContrast: highContrast,
                onTap: () => _onTabChanged(context, 2),
              ),
              _buildDivider(isDark, currentIndex == 2 || currentIndex == 3),
              _ViewModeSegment(
                icon: CupertinoIcons.checkmark_circle,
                tooltip: 'Ready Queue',
                isSelected: currentIndex == 3,
                activeColor: activeColor,
                highContrast: highContrast,
                onTap: () => _onTabChanged(context, 3),
              ),
              _buildDivider(isDark, currentIndex == 3 || currentIndex == 4),
              _ViewModeSegment(
                icon: CupertinoIcons.exclamationmark_circle,
                tooltip: 'Blocked Issues',
                isSelected: currentIndex == 4,
                activeColor: activeColor,
                highContrast: highContrast,
                onTap: () => _onTabChanged(context, 4),
              ),
              _buildDivider(isDark, currentIndex == 4 || currentIndex == 5),
              _ViewModeSegment(
                icon: CupertinoIcons.arrow_branch,
                tooltip: 'Dependency Graph',
                isSelected: currentIndex == 5,
                activeColor: activeColor,
                highContrast: highContrast,
                onTap: () => _onTabChanged(context, 5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDivider(bool isDark, bool hideDivider) {
    if (hideDivider) return const SizedBox(width: 1);
    return Container(
      width: 1,
      height: 12,
      color: isDark
          ? MacosColors.white.withValues(alpha: 0.15)
          : MacosColors.black.withValues(alpha: 0.15),
    );
  }
}

class _ViewModeSegment extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final bool isSelected;
  final Color activeColor;
  final bool highContrast;
  final VoidCallback onTap;

  const _ViewModeSegment({
    required this.icon,
    required this.tooltip,
    required this.isSelected,
    required this.activeColor,
    required this.highContrast,
    required this.onTap,
  });

  @override
  State<_ViewModeSegment> createState() => _ViewModeSegmentState();
}

class _ViewModeSegmentState extends State<_ViewModeSegment> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = MacosTheme.of(context);
    return Semantics(
      button: true,
      selected: widget.isSelected,
      label: widget.tooltip,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: MacosTooltip(
          message: widget.tooltip,
          child: GestureDetector(
            onTap: widget.onTap,
            behavior: HitTestBehavior.opaque,
            child: Container(
              width: 30,
              height: 22,
              decoration: BoxDecoration(
                color: widget.isSelected
                    ? widget.activeColor
                    : MacosColors.transparent,
                borderRadius: BorderRadius.circular(4.0),
                border: _focused
                    ? Border.all(color: theme.primaryColor, width: 1.5)
                    : (widget.highContrast && widget.isSelected
                          ? Border.all(color: theme.dividerColor)
                          : null),
                boxShadow: widget.isSelected
                    ? [
                        BoxShadow(
                          color: MacosColors.black.withValues(alpha: 0.1),
                          offset: const Offset(0, 1),
                          blurRadius: 1,
                        ),
                        BoxShadow(
                          color: MacosColors.black.withValues(alpha: 0.05),
                          offset: const Offset(0, 0),
                          blurRadius: 0.5,
                          spreadRadius: 0.5,
                        ),
                      ]
                    : null,
              ),
              child: Center(
                child: MacosIcon(
                  widget.icon,
                  size: 16,
                  color: theme.typography.body.color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
