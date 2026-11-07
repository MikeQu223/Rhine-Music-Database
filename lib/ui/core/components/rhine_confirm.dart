import 'package:flutter/material.dart';

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';
import 'rhine_modal_sheet.dart';

/// Two-action confirmation body. Use [showRhineConfirm] for the standard modal
/// route so barrier/back behaviour matches the rest of the shell.
class RhineConfirmDialog extends StatelessWidget {
  const RhineConfirmDialog({
    super.key,
    required this.title,
    required this.message,
    required this.onConfirm,
    required this.onCancel,
    this.confirmLabel = '确认',
    this.cancelLabel = '取消',
    this.destructive = false,
  });

  final String title;
  final String message;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;
  final String confirmLabel;
  final String cancelLabel;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;

    return RhineModalSheet(
      presentation: RhineModalPresentation.dialog,
      title: title,
      child: Text(
        message,
        style: context.rhineType.body.copyWith(color: colors.inkSecondary),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: onCancel,
          style: TextButton.styleFrom(
            minimumSize: const Size(
              RhineSizes.actionMinWidth,
              RhineSizes.minTouchTarget,
            ),
            foregroundColor: colors.inkSecondary,
          ),
          child: Text(cancelLabel),
        ),
        FilledButton(
          onPressed: onConfirm,
          style: FilledButton.styleFrom(
            minimumSize: const Size(
              RhineSizes.actionMinWidth,
              RhineSizes.minTouchTarget,
            ),
            backgroundColor: destructive ? colors.danger : colors.accent,
            foregroundColor: destructive ? colors.canvas : colors.onAccent,
          ),
          child: Text(confirmLabel),
        ),
      ],
    );
  }
}

/// Shows a confirmation dialog and resolves to the user's choice.
Future<bool> showRhineConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确认',
  String cancelLabel = '取消',
  bool destructive = false,
}) async {
  final RhineColors colors = context.rhineColors;
  final layout = context.rhineLayout;
  if (layout.isPortrait && !layout.isTablet) {
    final bool? sheetResult = await showRhineSheet<bool>(
      context,
      title: title,
      builder: (BuildContext sheetContext) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              message,
              style: context.rhineType.body.copyWith(color: colors.inkSecondary),
            ),
            const SizedBox(height: RhineSpacing.xxl),
            Wrap(
              spacing: RhineSpacing.md,
              runSpacing: RhineSpacing.md,
              alignment: WrapAlignment.end,
              children: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(sheetContext).pop(false),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(
              RhineSizes.actionMinWidth,
              RhineSizes.minTouchTarget,
            ),
                    foregroundColor: colors.inkSecondary,
                  ),
                  child: Text(cancelLabel),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(sheetContext).pop(true),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(
              RhineSizes.actionMinWidth,
              RhineSizes.minTouchTarget,
            ),
                    backgroundColor: destructive ? colors.danger : colors.accent,
                    foregroundColor: destructive ? colors.canvas : colors.onAccent,
                  ),
                  child: Text(confirmLabel),
                ),
              ],
            ),
          ],
        );
      },
    );
    return sheetResult ?? false;
  }
  final bool? result = await showDialog<bool>(
    context: context,
    barrierColor: colors.scrim.withValues(alpha: 0.52),
    builder: (BuildContext dialogContext) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(RhineSpacing.xxl),
          child: RhineConfirmDialog(
            title: title,
            message: message,
            confirmLabel: confirmLabel,
            cancelLabel: cancelLabel,
            destructive: destructive,
            onConfirm: () => Navigator.of(dialogContext).pop(true),
            onCancel: () => Navigator.of(dialogContext).pop(false),
          ),
        ),
      );
    },
  );
  return result ?? false;
}
