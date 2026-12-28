import 'package:material_ui/material_ui.dart';

import 'context.dart';
import 'icons/icons.dart';
import 'shape.dart';
import 'surface.dart';
import 'typography.dart';

abstract final class QuickActionsLayout {
  static const maxWidth = 360.0;
  static const horizontalPadding = 16.0;
  static const topPadding = 14.0;
  static const contentGap = 20.0;
}

/// Compact icon-and-label shortcut used above a page's content.
class QuickActionButton extends StatelessWidget {
  const QuickActionButton({
    required this.label,
    required this.glyph,
    required this.onTap,
    super.key,
  });

  final String label;
  final Glyph glyph;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final enabled = onTap != null;
    final iconColor = enabled
        ? colorScheme.onSurfaceVariant
        : colorScheme.onSurfaceVariant.withValues(alpha: .38);
    final textColor = enabled
        ? colorScheme.onSurface
        : colorScheme.onSurface.withValues(alpha: .38);
    return Material(
      color: SurfaceLevel.card.colorOf(colorScheme),
      shape: AppShape.all(12).copyWith(
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: .4),
        ),
      ),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 38,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 5,
            children: [
              GlyphIcon(glyph, size: 15, color: iconColor),
              Text(
                label,
                maxLines: 1,
                style: AppTextStyle.subheadline
                    .of(context, emphasized: true)
                    .copyWith(color: textColor),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
