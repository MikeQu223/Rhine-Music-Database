import 'package:flutter/material.dart';

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';
import 'rhine_progress.dart';

/// Shared centred frame for empty/error/loading states that must survive a
/// 320x480 viewport and a raised keyboard without overflowing.
class _RhineStatusFrame extends StatelessWidget {
  const _RhineStatusFrame({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(RhineSpacing.huge),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// No-results / empty collection state.
class RhineEmptyState extends StatelessWidget {
  const RhineEmptyState({
    super.key,
    required this.title,
    this.message,
    this.icon = Icons.inbox_outlined,
    this.action,
  });

  final String title;
  final String? message;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    return _RhineStatusFrame(
      children: <Widget>[
        Icon(icon, size: RhineSizes.iconLarge, color: colors.inkTertiary),
        const SizedBox(height: RhineSpacing.xl),
        Text(title, textAlign: TextAlign.center, style: type.title.copyWith(color: colors.ink)),
        if (message != null) ...<Widget>[
          const SizedBox(height: RhineSpacing.sm),
          Text(message!, textAlign: TextAlign.center, style: type.body.copyWith(color: colors.inkSecondary)),
        ],
        if (action != null) ...<Widget>[
          const SizedBox(height: RhineSpacing.xl),
          action!,
        ],
      ],
    );
  }
}

/// Recoverable failure state with an optional retry action.
class RhineErrorState extends StatelessWidget {
  const RhineErrorState({
    super.key,
    required this.title,
    this.message,
    this.retryLabel = '重试',
    this.onRetry,
  });

  final String title;
  final String? message;
  final String retryLabel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    return _RhineStatusFrame(
      children: <Widget>[
        Icon(Icons.error_outline_rounded, size: RhineSizes.iconLarge, color: colors.danger),
        const SizedBox(height: RhineSpacing.xl),
        Text(title, textAlign: TextAlign.center, style: type.title.copyWith(color: colors.ink)),
        if (message != null) ...<Widget>[
          const SizedBox(height: RhineSpacing.sm),
          Text(message!, textAlign: TextAlign.center, style: type.body.copyWith(color: colors.inkSecondary)),
        ],
        if (onRetry != null) ...<Widget>[
          const SizedBox(height: RhineSpacing.xl),
          TextButton.icon(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              minimumSize: const Size(88, RhineSizes.minTouchTarget),
              foregroundColor: colors.accent,
            ),
            icon: const Icon(Icons.refresh_rounded, size: RhineSizes.icon),
            label: Text(retryLabel),
          ),
        ],
      ],
    );
  }
}

/// Loading state with a live-region announcement for screen readers.
class RhineLoadingState extends StatelessWidget {
  const RhineLoadingState({super.key, this.label = '载入中'});

  final String label;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    return Semantics(
      liveRegion: true,
      label: label,
      child: _RhineStatusFrame(
        children: <Widget>[
          SizedBox(
            width: RhineSizes.iconLarge,
            height: RhineSizes.iconLarge,
            child: CircularProgressIndicator(strokeWidth: RhineSizes.progressTrack, color: colors.accent),
          ),
          const SizedBox(height: RhineSpacing.xl),
          Text(label, textAlign: TextAlign.center, style: type.body.copyWith(color: colors.inkSecondary)),
          const SizedBox(height: RhineSpacing.md),
          SizedBox(
            width: 120,
            child: RhineProgress(value: null, color: colors.accent, trackColor: colors.rule),
          ),
        ],
      ),
    );
  }
}
