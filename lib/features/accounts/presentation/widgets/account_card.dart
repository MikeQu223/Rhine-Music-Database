/// 账号卡片：昵称、头像、UID、会员与失败/失效提示。
library;

import 'package:flutter/material.dart';

import '../../../../domain/provider.dart';
import '../../application/session_controller.dart';

class AccountCard extends StatelessWidget {
  const AccountCard({
    super.key,
    required this.session,
    required this.onLogout,
  });

  final SessionController session;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final account = session.account;
    final initial = account.displayName.isEmpty
        ? '?'
        : String.fromCharCode(account.displayName.runes.first);
    return Card(
      key: const ValueKey<String>('accounts.card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                CircleAvatar(
                  radius: 28,
                  child: Text(initial, style: theme.textTheme.titleLarge),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        account.displayName,
                        key: const ValueKey<String>('accounts.card.name'),
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        session.platformLabel,
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'UID ${session.uidLabel}',
                        key: const ValueKey<String>('accounts.card.uid'),
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        session.membershipLabel,
                        key: const ValueKey<String>('accounts.card.membership'),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                if (session.isSignedIn && session.provider != MusicProvider.siren)
                  TextButton(
                    key: const ValueKey<String>('accounts.logout'),
                    onPressed: onLogout,
                    child: const Text('退出登录'),
                  ),
              ],
            ),
            if (session.isRestoring) ...<Widget>[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if (session.status.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                session.status,
                key: const ValueKey<String>('accounts.card.status'),
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (session.isLoginExpired) ...<Widget>[
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Icon(Icons.info_outline, size: 18, color: theme.colorScheme.error),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '登录已失效；本机歌单与收藏缓存不会被删除。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (session.error != null &&
                session.error!.isNotEmpty &&
                session.error != session.status) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                session.error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
