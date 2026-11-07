/// 歌单创建/改名/删除对话框；校验由调用方注入，避免 UI 复制平台规则。
library;

import 'package:flutter/material.dart';

Future<String?> showPlaylistNameDialog(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  required String initialValue,
  required int maxLength,
  required String? Function(String value) validate,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _PlaylistNameDialog(
      title: title,
      confirmLabel: confirmLabel,
      initialValue: initialValue,
      maxLength: maxLength,
      validate: validate,
    ),
  );
}

Future<bool?> showDeletePlaylistDialog(
  BuildContext context, {
  required String playlistTitle,
}) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('library.playlist.delete.dialog'),
      title: const Text('删除歌单'),
      content: Text('确定删除“' + playlistTitle + '”？此操作不可撤销。'),
      actions: <Widget>[
        TextButton(
          key: const Key('library.playlist.delete.cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('library.playlist.delete.confirm'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
}

class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog({
    required this.title,
    required this.confirmLabel,
    required this.initialValue,
    required this.maxLength,
    required this.validate,
  });

  final String title;
  final String confirmLabel;
  final String initialValue;
  final int maxLength;
  final String? Function(String value) validate;

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final TextEditingController _text;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: widget.initialValue);
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initialValue.length,
    );
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _text.text.trim();
    final error = widget.validate(value);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('library.playlist.name.dialog'),
      title: Text(widget.title),
      content: TextField(
        key: const Key('library.playlist.name.field'),
        controller: _text,
        autofocus: true,
        maxLength: widget.maxLength,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: '歌单名称',
          errorText: _error.isEmpty ? null : _error,
        ),
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('library.playlist.name.cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('library.playlist.name.confirm'),
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
