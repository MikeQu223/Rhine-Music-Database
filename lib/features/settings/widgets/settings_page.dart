/// M5 设置页：按声明式目录渲染，修改后立即应用并持久化。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../settings_catalog.dart';
import '../settings_controller.dart';
import '../settings_models.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.controller, this.onBack});

  final SettingsController controller;
  final VoidCallback? onBack;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  SettingsController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _ensureLoaded();
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _ensureLoaded();
    }
  }

  void _ensureLoaded() {
    if (_controller.loaded) {
      return;
    }
    // 推迟到当前构建结束：load() 会同步 notifyListeners，
    // 若宿主已监听新控制器，构建期通知会触发 setState during build。
    scheduleMicrotask(() {
      if (!mounted || _controller.loaded) {
        return;
      }
      unawaited(_controller.load());
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
        leading: widget.onBack == null
            ? null
            : IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: '返回',
                onPressed: widget.onBack,
              ),
      ),
      body: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          if (_controller.loading) {
            return const Center(child: CircularProgressIndicator());
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (_controller.status.isNotEmpty) _statusBanner(theme),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (final section in _controller.sections)
                        ..._buildSection(theme, section),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _statusBanner(ThemeData theme) {
    return Material(
      key: const Key('settings-status'),
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _controller.status,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
            ),
            IconButton(
              key: const Key('settings-status-dismiss'),
              tooltip: '关闭提示',
              icon: const Icon(Icons.close, size: 18),
              onPressed: _controller.acknowledgeStatus,
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildSection(ThemeData theme, SettingsSection section) {
    final widgets = <Widget>[_sectionHeader(theme, section)];
    if (section.custom == 'provider-card') {
      widgets.add(_providerCard(theme));
    } else if (section.custom == 'storage') {
      widgets.addAll(_storageSection(theme));
    } else if (section.custom == 'update') {
      widgets.addAll(_updateSection());
    } else if (section.custom == 'project') {
      widgets.add(_projectSection());
    } else if (section.custom == 'defaults') {
      widgets.addAll(_defaultsSection(theme));
    } else {
      for (final descriptor in _controller.rowsOf(section.id)) {
        widgets.add(_descriptorRow(theme, descriptor));
      }
    }
    return widgets;
  }

  Widget _sectionHeader(ThemeData theme, SettingsSection section) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            section.titleEn,
            style: theme.textTheme.labelSmall?.copyWith(
              letterSpacing: 2,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 2),
          Text(section.titleZh, style: theme.textTheme.titleMedium),
        ],
      ),
    );
  }

  Widget _providerCard(ThemeData theme) {
    final controller = _controller;
    final accountAction = controller.signedIn ? controller.logout : controller.login;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'CURRENT PROVIDER / 当前平台',
              style: theme.textTheme.labelSmall?.copyWith(
                letterSpacing: 1.5,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 4),
            Text(controller.providerTitle, style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('settings-provider-switch'),
                onPressed: () => unawaited(controller.switchProvider()),
                child: const Text('切换平台 ▾'),
              ),
            ),
            const Divider(height: 24),
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(controller.accountLabel, style: theme.textTheme.bodyLarge),
                      const SizedBox(height: 2),
                      Text(controller.providerNote, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                if (controller.canToggleAccount)
                  TextButton(
                    key: const Key('settings-account-action'),
                    onPressed: () => unawaited(accountAction()),
                    child: Text(
                      controller.signedIn
                          ? '退出登录'
                          : '登录 / ' + controller.provider.displayName,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _descriptorRow(ThemeData theme, SettingDescriptor descriptor) {
    switch (descriptor.kind) {
      case SettingKind.toggle:
        return SwitchListTile(
          key: Key('settings-' + descriptor.id),
          title: Text(descriptor.titleZh),
          subtitle: descriptor.description.isEmpty ? null : Text(descriptor.description),
          value: _controller.isOn(descriptor.id),
          onChanged: (value) => unawaited(_onToggle(descriptor, value)),
        );
      case SettingKind.action:
        return ListTile(
          key: Key('settings-' + descriptor.id),
          title: Text(descriptor.titleZh),
          subtitle: descriptor.titleEn.isEmpty ? null : Text(descriptor.titleEn),
          trailing: Text(descriptor.actionLabel),
          onTap: () => unawaited(_onAction(descriptor)),
        );
      case SettingKind.stepper:
        return _stepperRow(theme, descriptor);
      case SettingKind.choice:
        final label = _controller.labelOf(descriptor.id);
        return ListTile(
          key: Key('settings-' + descriptor.id),
          title: Text(descriptor.titleZh),
          subtitle: Text(
            descriptor.titleEn.isEmpty ? label : descriptor.titleEn + ' · ' + label,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => unawaited(_pickChoice(descriptor)),
        );
      case SettingKind.link:
      case SettingKind.custom:
        return ListTile(
          key: Key('settings-' + descriptor.id),
          title: Text(descriptor.titleZh),
          subtitle: descriptor.titleEn.isEmpty ? null : Text(descriptor.titleEn),
        );
    }
  }

  Widget _stepperRow(ThemeData theme, SettingDescriptor descriptor) {
    final value = _controller.intValueOf(descriptor.id);
    final divisions = descriptor.step <= 0
        ? 0
        : (descriptor.maximum - descriptor.minimum) ~/ descriptor.step;
    final clamped = value.toDouble().clamp(
          descriptor.minimum.toDouble(),
          descriptor.maximum.toDouble(),
        );
    return ListTile(
      key: Key('settings-' + descriptor.id),
      title: Text(descriptor.titleZh),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Slider(
            value: clamped,
            min: descriptor.minimum.toDouble(),
            max: descriptor.maximum.toDouble(),
            divisions: divisions <= 0 ? null : divisions,
            label: _controller.labelOf(descriptor.id),
            onChanged: (next) => _controller.previewStepper(descriptor.id, next.round()),
            onChangeEnd: (next) =>
                unawaited(_controller.setStepper(descriptor.id, next.round())),
          ),
          Text(
            descriptor.titleEn + ' · ' + _controller.labelOf(descriptor.id),
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Future<void> _pickChoice(SettingDescriptor descriptor) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final choices = _controller.choicesOf(descriptor.id);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.6,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    descriptor.titleZh,
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: <Widget>[
                      for (final choice in choices)
                        ListTile(
                          key: Key(
                            'settings-choice-' + descriptor.id + '-' + choice.value,
                          ),
                          title: Text(choice.label),
                          trailing: choice.value == _controller.valueOf(descriptor.id)
                              ? const Icon(Icons.check)
                              : null,
                          onTap: () => Navigator.of(sheetContext).pop(choice.value),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (selected == null) {
      return;
    }
    await _controller.setValue(descriptor.id, selected);
  }

  Future<void> _onToggle(SettingDescriptor descriptor, bool value) async {
    if (descriptor.id == 'disc-rotation' && value) {
      final confirmed = await _confirmDiscRotation();
      if (!confirmed) {
        return;
      }
    }
    await _controller.setValue(descriptor.id, value ? settingOn : settingOff);
  }

  Future<bool> _confirmDiscRotation() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('开启前请确认资源与功耗风险'),
        content: const Text(
          '唱片旋转需要持续刷新画面。\n'
          '开启后会增加 CPU / GPU 占用、耗电和发热，可能缩短电池续航。\n'
          '仅当前歌曲的详情页和歌词页旋转；资源库、暂停和后台均不旋转。\n'
          '该功能默认关闭，减少动态效果开启时也不会旋转。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('保持关闭'),
          ),
          FilledButton(
            key: const Key('settings-disc-rotation-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('了解风险，仍然开启'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _onAction(SettingDescriptor descriptor) async {
    if (descriptor.id == 'replay') {
      await _controller.replayStartup();
    }
  }

  List<Widget> _storageSection(ThemeData theme) {
    final controller = _controller;
    return <Widget>[
      ListTile(
        title: const Text('清除缓存'),
        subtitle: const Text('清理元数据、歌词、封面与列表缓存，保留主题和账号。'),
        trailing: FilledButton(
          key: const Key('settings-clear-cache'),
          onPressed: controller.clearingCache ? null : () => unawaited(controller.clearCache()),
          child: Text(controller.clearingCache ? '清除中…' : '清除缓存'),
        ),
      ),
      if (controller.cacheMessage.isNotEmpty)
        Padding(
          key: const Key('settings-cache-message'),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(controller.cacheMessage, style: theme.textTheme.bodySmall),
        ),
    ];
  }

  List<Widget> _updateSection() {
    final version = _controller.version.isEmpty ? '未知' : _controller.version;
    final channel = _controller.isDevelopmentBuild ? ' · 开发版' : '';
    return <Widget>[
      ListTile(
        title: const Text('当前版本'),
        subtitle: Text(version + channel),
      ),
      if (_controller.commitTitle.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            _controller.commitTitle,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ];
  }

  Widget _projectSection() {
    return Column(
      children: <Widget>[
        for (final entry in SettingsCatalog.projects)
          ListTile(
            dense: true,
            title: Text(entry.titleZh),
            subtitle: Text(entry.reference),
          ),
      ],
    );
  }

  List<Widget> _defaultsSection(ThemeData theme) {
    return <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            key: const Key('settings-restore-defaults'),
            onPressed: _controller.restoring
                ? null
                : () => unawaited(_controller.restoreDefaults()),
            child: Text(_controller.restoring ? '恢复中…' : '恢复默认设置'),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text(
          '仅重置终端偏好，平台、账号与更新状态保持不变。',
          style: theme.textTheme.bodySmall,
        ),
      ),
    ];
  }
}
