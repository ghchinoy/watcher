import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:macos_ui/macos_ui.dart';
import '../utils/accessibility_utils.dart';

/// UI-01 (r1f.4 sibling): a single, reusable label chip used across the app
/// so padding, sizing, and colors stay consistent — mirrors [PriorityBadge]'s
/// established shape exactly (see lib/widgets/priority_badge.dart).
///
/// Color assignment is DETERMINISTIC and CLIENT-SIDE ONLY: each label string
/// is hashed into a small, fixed, colorblind-friendly palette (adapted from
/// beads_viewer's Dracula-derived 10-color `LABEL_COLORS` set — see
/// docs/LABEL_AND_FEATURE_COMPARISON_beads_viewer.md). Nothing is persisted
/// and bd's label store gains no new schema/color column — this is purely a
/// rendering convenience, same as `bv`'s approach.
///
/// Special-case: labels prefixed `status:` render in neutral gray instead of
/// a hashed color, since they are metadata-about-metadata (seen in real
/// project data) rather than a user-chosen tag.
class LabelChip extends StatelessWidget {
  final String label;

  /// When true, render a more compact chip (smaller font/padding) for dense
  /// rows like Tree nodes, Kanban cards, and Ready/Blocked list rows.
  final bool compact;

  /// Optional remove affordance: when provided, a small "x" glyph is shown
  /// after the label text and tapping it invokes this callback. Left null
  /// (the default) in every read-only display context (Tree/Kanban/Ready/
  /// Blocked) — only the Inspector's editable labels section passes one.
  final VoidCallback? onRemove;

  const LabelChip({
    super.key,
    required this.label,
    this.compact = false,
    this.onRemove,
  });

  // A fixed, colorblind-friendly 10-color palette inspired by beads_viewer's
  // Dracula-derived LABEL_COLORS set, adapted into CupertinoDynamicColor pairs.
  // Every light and dark entry is verified >= 4.5:1 (WCAG AA / Apple HIG) when
  // rendered at 9–10pt over its own 0.15-alpha chip fill on #FFFFFF (light)
  // and #28282B (dark) surfaces.
  static const List<CupertinoDynamicColor> _palette = [
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF0369A1), // Cyan (4.76:1 light)
      darkColor: Color(0xFF8BE9FD), // Cyan (7.20:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF166534), // Green (5.67:1 light)
      darkColor: Color(0xFF50FA7B), // Green (7.36:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF9A3412), // Orange (5.73:1 light)
      darkColor: Color(0xFFFFB86C), // Orange (6.15:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFFBE185D), // Pink (4.70:1 light)
      darkColor: Color(0xFFFF79C6), // Pink (4.77:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF6D28D9), // Purple (5.55:1 light)
      darkColor: Color(0xFFBD93F9), // Purple (4.66:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF854D0E), // Yellow (5.47:1 light)
      darkColor: Color(0xFFF1FA8C), // Yellow (8.43:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFFB91C1C), // Red (5.01:1 light)
      darkColor: Color(0xFFFF8585), // Red (4.81:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF3B4B85), // Blue-gray (6.54:1 light)
      darkColor: Color(0xFF9BB0F5), // Blue-gray (5.16:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF4338CA), // Indigo (6.18:1 light)
      darkColor: Color(0xFFA5B4FC), // Indigo (5.41:1 dark)
    ),
    CupertinoDynamicColor.withBrightness(
      color: Color(0xFF4B5063), // Neutral (6.34:1 light)
      darkColor: Color(0xFFCBD5E1), // Neutral (6.79:1 dark)
    ),
  ];

  static Color colorFor(String label, BuildContext context) {
    if (label.startsWith('status:')) {
      return MacosDynamicColor.resolve(MacosColors.systemGrayColor, context);
    }
    // Simple deterministic string hash (djb2-style) so the same label
    // always maps to the same palette entry, regardless of which other
    // labels happen to be loaded.
    var hash = 5381;
    for (final unit in label.codeUnits) {
      hash = ((hash << 5) + hash + unit) & 0x7fffffff;
    }
    final dynamicColor = _palette[hash % _palette.length];
    return CupertinoDynamicColor.resolve(dynamicColor, context);
  }

  @override
  Widget build(BuildContext context) {
    final color = colorFor(label, context);
    final highContrast = isHighContrast(context);
    return Semantics(
      label: 'Label $label',
      child: MacosTooltip(
        message: label,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 4 : 6,
            vertical: compact ? 0 : 1,
          ),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: color.withValues(alpha: highContrast ? 0.85 : 0.3),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: compact ? 9 : 10,
                  color: color,
                  fontWeight: FontWeight.w600,
                  height: 1.0,
                ),
              ),
              if (onRemove != null) ...[
                SizedBox(width: compact ? 2 : 3),
                Semantics(
                  button: true,
                  label: 'Remove label $label',
                  onTap: onRemove,
                  child: FocusableActionDetector(
                    mouseCursor: SystemMouseCursors.click,
                    actions: <Type, Action<Intent>>{
                      ActivateIntent: CallbackAction<ActivateIntent>(
                        onInvoke: (_) {
                          onRemove?.call();
                          return null;
                        },
                      ),
                    },
                    child: GestureDetector(
                      onTap: onRemove,
                      behavior: HitTestBehavior.opaque,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        child: Center(
                          child: MacosIcon(
                            CupertinoIcons.xmark,
                            size: compact ? 8 : 9,
                            color: color,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
