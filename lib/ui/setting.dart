import 'package:fl_clash/ui/context.dart';
import 'package:fl_clash/ui/button.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:material_ui/material_ui.dart';

import 'card.dart';

class SettingTextCard extends StatelessWidget {
  final String text;
  final bool? isSelected;
  final VoidCallback onPressed;

  const SettingTextCard(
    this.text, {
    super.key,
    this.isSelected,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return CommonCard(
      onPressed: onPressed,
      isSelected: isSelected,
      fillsSelection: true,
      child: Container(
        // On the chip scale, as a member of the chip family a filter joins.
        height: TonalButtonSize.section.button,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyle.subheadline
              .of(context, emphasized: true)
              .copyWith(
                color: isSelected == true
                    ? context.colorScheme.onPrimary
                    : context.colorScheme.onSurface,
              ),
        ),
      ),
    );
  }
}
