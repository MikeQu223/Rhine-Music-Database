/// 登录面板：二维码、短信、冷却、失败/过期/取消与重试。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../application/session_controller.dart';
import '../../domain/account_scope.dart';
import '../../domain/login_method.dart';
import '../../domain/login_state.dart';

class LoginPanel extends StatefulWidget {
  const LoginPanel({super.key, required this.session});

  final SessionController session;

  @override
  State<LoginPanel> createState() => _LoginPanelState();
}

class _LoginPanelState extends State<LoginPanel> {
  final TextEditingController _phone = TextEditingController();
  final TextEditingController _captcha = TextEditingController();
  LoginMethod? _selected;

  @override
  void initState() {
    super.initState();
    _phone.addListener(_refresh);
    _captcha.addListener(_refresh);
  }

  @override
  void dispose() {
    _phone.removeListener(_refresh);
    _captcha.removeListener(_refresh);
    _phone.dispose();
    _captcha.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) {
      setState(() {});
    }
  }

  List<LoginMethod> _methods(AccountScope scope) => LoginMethod.forProvider(scope.provider)
      .where((method) => method.edition == scope.edition)
      .toList(growable: false);

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[session, session.login]),
      builder: (context, _) {
        if (!session.scope.supportsLogin) {
          return const SizedBox.shrink();
        }
        final methods = _methods(session.scope);
        if (methods.isEmpty) {
          return const SizedBox.shrink();
        }
        final selected = _selected != null && methods.contains(_selected)
            ? _selected
            : (session.login.state.method != null &&
                    methods.contains(session.login.state.method)
                ? session.login.state.method
                : null);
        final signedIn = session.isSignedIn && !session.isLoginExpired;

        return Card(
          key: const ValueKey<String>('accounts.login.panel'),
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('登录', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                if (signedIn)
                  Row(
                    children: <Widget>[
                      Icon(Icons.check_circle_outline,
                          color: Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('当前账号已登录。')),
                    ],
                  )
                else ...<Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final method in methods)
                        ChoiceChip(
                          key: ValueKey<String>(
                              'accounts.login.method.${method.name}'),
                          label: Text(method.label),
                          selected: selected == method,
                          onSelected: (value) {
                            if (!value) {
                              return;
                            }
                            unawaited(_choose(method));
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (selected == null)
                    const Text('选择一种登录方式。')
                  else if (selected.isQr)
                    _QrSection(session: session, method: selected)
                  else
                    _SmsSection(
                      session: session,
                      phone: _phone,
                      captcha: _captcha,
                      onCancel: () {
                        setState(() => _selected = null);
                        unawaited(session.resetLogin());
                      },
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _choose(LoginMethod method) async {
    final previous = _selected;
    setState(() => _selected = method);
    final state = widget.session.login.state;
    if (state.method == method && (state.isBusy || state.phase == LoginPhase.idle)) {
      return;
    }
    final started = await widget.session.beginLogin(method);
    if (!mounted || started) {
      return;
    }
    // 作用域在点击与开始之间切换：回滚选择，避免面板停在无效方式上。
    setState(() => _selected = previous);
  }
}

class _QrSection extends StatelessWidget {
  const _QrSection({required this.session, required this.method});

  final SessionController session;
  final LoginMethod method;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = session.login.state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (method == LoginMethod.qqQr || method == LoginMethod.qqWechat)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'QQ 音乐 7 天内最多登录 5 台设备；设备超限时请先在 QQ 音乐设备管理中清理。',
              style: theme.textTheme.bodySmall,
            ),
          ),
        if (state.phase == LoginPhase.preparing)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (state.phase.isQrVisible && state.qrPayload.isNotEmpty)
          _QrPayload(payload: state.qrPayload)
        else if (state.qrImage.isNotEmpty && state.phase.isQrVisible)
          _QrImage(dataUri: state.qrImage)
        else if (state.phase == LoginPhase.success)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Row(
              children: <Widget>[
                Icon(Icons.check_circle_outline),
                SizedBox(width: 8),
                Text('登录成功'),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Text(
          state.effectiveStatus,
          key: const ValueKey<String>('accounts.login.status'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: state.error == null ? null : theme.colorScheme.error,
          ),
        ),
        if (state.cooldown > Duration.zero) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            state.cooldownLabel,
            key: const ValueKey<String>('accounts.login.cooldown'),
            style: theme.textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            if (state.isBusy)
              OutlinedButton(
                key: const ValueKey<String>('accounts.login.cancel'),
                onPressed: () => unawaited(session.cancelLogin()),
                child: const Text('取消登录'),
              ),
            if (state.canRegenerate)
              FilledButton.tonalIcon(
                key: const ValueKey<String>('accounts.login.regenerate'),
                onPressed: () => unawaited(session.beginLogin(method)),
                icon: const Icon(Icons.refresh),
                label: Text(state.phase == LoginPhase.expired ? '重新生成二维码' : '刷新二维码'),
              ),
          ],
        ),
      ],
    );
  }
}

class _QrImage extends StatelessWidget {
  const _QrImage({required this.dataUri});

  final String dataUri;

  @override
  Widget build(BuildContext context) {
    final bytes = _decode(dataUri);
    if (bytes == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('二维码格式无效，请重新生成。'),
      );
    }
    return Center(
      child: Container(
        key: const ValueKey<String>('accounts.login.qr'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        ),
        child: Image.memory(
          bytes,
          width: 220,
          height: 220,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) => const SizedBox(
            width: 220,
            height: 220,
            child: Center(child: Text('二维码读取失败')),
          ),
        ),
      ),
    );
  }

  Uint8List? _decode(String value) {
    final comma = value.indexOf(',');
    if (comma < 0 || comma == value.length - 1) {
      return null;
    }
    try {
      return base64Decode(value.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }
}

/// 本地渲染二维码（网易云）：内容来自 QrLocalPayload，不请求任何图片服务。
class _QrPayload extends StatelessWidget {
  const _QrPayload({required this.payload});

  final String payload;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        key: const ValueKey<String>('accounts.login.qr'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        ),
        child: QrImageView(
          data: payload,
          size: 220,
          padding: EdgeInsets.zero,
          backgroundColor: Colors.white,
          semanticsLabel: '网易云登录二维码',
          errorStateBuilder: (context, error) => const SizedBox(
            width: 220,
            height: 220,
            child: Center(child: Text('二维码生成失败')),
          ),
        ),
      ),
    );
  }
}

class _SmsSection extends StatelessWidget {
  const _SmsSection({
    required this.session,
    required this.phone,
    required this.captcha,
    required this.onCancel,
  });

  final SessionController session;
  final TextEditingController phone;
  final TextEditingController captcha;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = session.login.state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextField(
          key: const ValueKey<String>('accounts.login.phone'),
          controller: phone,
          keyboardType: TextInputType.phone,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(11),
          ],
          decoration: const InputDecoration(
            labelText: '手机号',
            hintText: '中国大陆 11 位手机号',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: TextField(
                key: const ValueKey<String>('accounts.login.captcha'),
                controller: captcha,
                keyboardType: TextInputType.number,
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(8),
                ],
                decoration: const InputDecoration(
                  labelText: '短信验证码',
                  hintText: '4–8 位数字',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: OutlinedButton(
                key: const ValueKey<String>('accounts.login.send'),
                onPressed: state.canSendSms && phone.text.trim().isNotEmpty
                    ? () => unawaited(session.login.sendSmsCode(phone.text))
                    : null,
                child: Text(
                  state.smsCooldown > Duration.zero
                      ? '${state.smsCooldown.inSeconds}s 后重发'
                      : '发送验证码',
                ),
              ),
            ),
          ],
        ),
        if (state.smsCooldown > Duration.zero)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '短信重发冷却：${state.smsCooldownLabel}',
              style: theme.textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 10),
        Text(
          state.effectiveStatus,
          key: const ValueKey<String>('accounts.login.status'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: state.error == null ? null : theme.colorScheme.error,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton(
              key: const ValueKey<String>('accounts.login.submit'),
              onPressed:
                  state.phase == LoginPhase.confirming ||
                          state.phase == LoginPhase.preparing
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          unawaited(session.login.submitSmsCode(
                            phone: phone.text,
                            captcha: captcha.text,
                          ));
                        },
              child: Text(switch (state.phase) {
                LoginPhase.confirming => '正在登录…',
                LoginPhase.preparing => '正在发送…',
                _ => '登录',
              }),
            ),
            OutlinedButton(
              key: const ValueKey<String>('accounts.login.cancel'),
              onPressed: onCancel,
              child: const Text('取消'),
            ),
          ],
        ),
        if (state.phase == LoginPhase.failed &&
            state.error != null &&
            !state.error!.contains('手机号码')) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            '可修改后重试；不会自动重复提交。',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}
