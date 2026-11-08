/// 账号页：平台选择、账号卡片与六种登录入口。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../domain/provider.dart';
import '../application/session_controller.dart';
import 'widgets/account_card.dart';
import 'widgets/account_scope_selector.dart';
import 'widgets/login_panel.dart';

class AccountsScreen extends StatelessWidget {
  const AccountsScreen({
    super.key,
    required this.session,
    this.onClose,
  });

  final SessionController session;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: session,
      builder: (context, _) {
        return Scaffold(
          key: const ValueKey<String>('accounts.screen'),
          appBar: AppBar(
            title: const Text('账号'),
            leading: onClose == null
                ? null
                : IconButton(
                    key: const ValueKey<String>('accounts.close'),
                    onPressed: onClose,
                    icon: const Icon(Icons.close),
                    tooltip: '关闭',
                  ),
          ),
          body: SafeArea(
            child: RefreshIndicator(
              onRefresh: session.refreshAccount,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: <Widget>[
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Text(
                            '当前平台',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 8),
                          AccountScopeSelector(
                            session: session,
                            onSelected: (scope) {
                              unawaited(session.switchTo(scope));
                            },
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '切换平台会停止当前播放，并显示该平台独立的账号与内容；本地平台按计划隐藏。',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 16),
                          AccountCard(
                            session: session,
                            onLogout: () {
                              // 退出失败由 session.status/error 呈现；兜底避免
                              // VoidCallback 丢弃的 Future 成为未处理异常。
                              unawaited(
                                _confirmLogout(context).catchError((Object _) {}),
                              );
                            },
                          ),
                          if (session.provider != MusicProvider.siren) ...<Widget>[
                            const SizedBox(height: 16),
                            LoginPanel(session: session),
                          ],
                          const SizedBox(height: 12),
                          Text(
                            '塞壬唱片为官网曲库，不需要登录；其内容与收藏在 M5 接入。',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('退出登录？'),
        content: const Text(
          '退出后将停止播放并清空最近播放记录，本机歌单与主题偏好保留。',
        ),
        actions: <Widget>[
          TextButton(
            key: const ValueKey<String>('accounts.logout.cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey<String>('accounts.logout.confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await session.logout();
    }
  }
}
