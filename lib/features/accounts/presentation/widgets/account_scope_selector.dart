/// 平台与酷狗版本选择；本地平台按计划隐藏。
library;

import 'package:flutter/material.dart';

import '../../../../domain/provider.dart';
import '../../domain/account_scope.dart';
import '../../application/session_controller.dart';

class AccountScopeSelector extends StatelessWidget {
  const AccountScopeSelector({
    super.key,
    required this.session,
    required this.onSelected,
  });

  final SessionController session;
  final ValueChanged<AccountScope> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scope = session.scope;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final provider in PlatformFeatures.switchableProviders)
              ChoiceChip(
                key: ValueKey<String>('accounts.platform.${provider.wire}'),
                label: Text(provider.displayName),
                selected: scope.provider == provider,
                onSelected: (selected) {
                  if (!selected || scope.provider == provider) {
                    return;
                  }
                  onSelected(AccountScope.forProvider(
                    provider,
                    edition: provider == MusicProvider.kugou
                        ? scope.edition
                        : KugouEdition.standard,
                  ));
                },
              ),
          ],
        ),
        if (scope.provider == MusicProvider.kugou) ...<Widget>[
          const SizedBox(height: 12),
          Text('酷狗版本', style: theme.textTheme.labelMedium),
          const SizedBox(height: 6),
          SegmentedButton<KugouEdition>(
            key: const ValueKey<String>('accounts.kugou.edition'),
            segments: const <ButtonSegment<KugouEdition>>[
              ButtonSegment<KugouEdition>(
                value: KugouEdition.standard,
                label: Text('标准版'),
              ),
              ButtonSegment<KugouEdition>(
                value: KugouEdition.concept,
                label: Text('概念版'),
              ),
            ],
            selected: <KugouEdition>{scope.edition},
            onSelectionChanged: (selection) {
              final edition = selection.first;
              if (edition != scope.edition) {
                onSelected(AccountScope.kugou(edition));
              }
            },
          ),
          const SizedBox(height: 6),
          Text(
            '标准版与概念版使用独立账号与独立扫码，切换版本不会串用凭据。',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}
