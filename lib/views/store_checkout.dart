import 'package:gvboard/common/dialog.dart';
import 'package:gvboard/gvboard/gvboard.dart';
import 'package:gvboard/pages/internal_browser.dart';
import 'package:gvboard/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

String storeMoney(num cents) => (cents / 100).toStringAsFixed(2);

/// The confirm-order dialog: the price breakdown, then the payment methods
/// as selectable rows, with 取消/确认 as the only actions — so the default
/// (filled) action stays the actual confirm, whatever the method count.
/// Only shown through [showConfirmOrderDialog], which mirrors
/// `ConfirmOrderDialog.options` in its return contract.
class _ConfirmOrderDialog extends StatefulWidget {
  const _ConfirmOrderDialog({
    required this.title,
    required this.total,
    this.details = const [],
    this.notes = const [],
    this.options = const [],
  });

  final String title;

  /// Amount rows shown above the total, as (label, cents).
  final List<(String, num)> details;

  /// Total to pay, in cents.
  final num total;

  /// Warning lines shown under the total.
  final List<String> notes;

  /// Payment methods as (method id, name); empty for a zero-amount order.
  final List<(int, String)> options;

  @override
  State<_ConfirmOrderDialog> createState() => _ConfirmOrderDialogState();
}

class _ConfirmOrderDialogState extends State<_ConfirmOrderDialog> {
  int? _selected;

  @override
  void initState() {
    super.initState();
    if (widget.options case [final first, ...]) _selected = first.$1;
  }

  @override
  Widget build(BuildContext context) {
    return CommonDialog(
      title: widget.title,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: widget.options.isEmpty
              ? () => Navigator.of(context).pop(0)
              : () => Navigator.of(context).pop(_selected),
          child: Text(widget.options.isEmpty ? '确认创建订单' : '确认支付'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (label, amount) in widget.details)
            Text('$label：¥${storeMoney(amount)}'),
          Text(
            '应付：¥${storeMoney(widget.total)}',
            style: AppTextStyle.headline.of(context, emphasized: true),
          ),
          for (final note in widget.notes) Text(note),
          if (widget.options.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('选择支付方式', style: context.listSubtitleStyle),
            const SizedBox(height: 8),
            for (final (id, name) in widget.options)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: CommonCard(
                  shape: AppShape.md,
                  isSelected: _selected == id,
                  onPressed: () => setState(() => _selected = id),
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(name, style: context.listTitleStyle),
                      ),
                      if (_selected == id) const SelectionCheck(),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Pops the chosen method: null for 取消, 0 for a zero-amount order, or the
/// method id. [options] mirrors the dialog widget's own `options` field.
Future<int?> showConfirmOrderDialog({
  required BuildContext context,
  required String title,
  required num total,
  List<(String, num)> details = const [],
  List<String> notes = const [],
  List<(int, String)> options = const [],
}) {
  return dialogs.showCommonDialog<int>(
    context: context,
    child: _ConfirmOrderDialog(
      title: title,
      total: total,
      details: details,
      notes: notes,
      options: options,
    ),
  );
}

/// Presents what [result] (a checkout response) carries: a QR code dialog,
/// the cashier page in the built-in browser, or nothing for the types that
/// need no further action (-1, 2). Throws when no usable link came back.
Future<void> presentCheckoutResult({
  required BuildContext context,
  required Map<String, dynamic> result,
}) async {
  final link = result['data'];
  final uri = link is String ? Uri.tryParse(link) : null;
  final type = (result['type'] as num?)?.toInt();
  if (type == 0 && link is String && link.isNotEmpty) {
    await dialogs.showCommonDialog(
      context: context,
      child: Builder(
        builder: (context) => CommonDialog(
          title: '扫码支付',
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
          child: QrCodeView(data: link, size: 200),
        ),
      ),
    );
  } else if (type == 1 &&
      uri != null &&
      ['http', 'https'].contains(uri.scheme)) {
    await InternalBrowserPage.open(context, link as String);
  } else if (type != -1 && type != 2) {
    throw const GvboardApiException('此支付方式未返回可用链接，请在订单记录查看');
  }
}
