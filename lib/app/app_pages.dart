/// 二级页面：队列与歌词。两者都直接绑定真实控制器，不存在占位文本。
library;

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../features/lyrics/lyrics_controller.dart';
import '../features/queue/queue.dart';

class QueuePage extends StatelessWidget {
  const QueuePage({
    super.key,
    required this.controller,
    this.onSelect,
    this.onClearUpcoming,
  });

  final PlaybackQueueController controller;
  final ValueChanged<int>? onSelect;
  final VoidCallback? onClearUpcoming;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, _) {
        final QueueState state = controller.state;
        final List<QueueItem> items = state.items;
        return Scaffold(
          appBar: AppBar(
            title: Text('播放队列 · ' + items.length.toString() + ' 首'),
            leading: IconButton(
              key: const ValueKey<String>('queue.back'),
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            actions: <Widget>[
              if (state.canRemove(state.index) && onClearUpcoming != null)
                TextButton(
                  key: const ValueKey<String>('queue.clear-upcoming'),
                  onPressed: onClearUpcoming,
                  child: const Text('清空待播'),
                ),
            ],
          ),
          body: items.isEmpty
              ? const Center(child: Text('队列为空'))
              : ListView.builder(
                  key: const ValueKey<String>('queue.list'),
                  itemCount: items.length,
                  itemBuilder: (BuildContext context, int row) {
                    final QueueItem item = items[row];
                    final bool current = row == state.index;
                    return ListTile(
                      key: ValueKey<String>('queue.item.' + row.toString()),
                      selected: current,
                      leading: current
                          ? const Icon(Icons.play_arrow)
                          : Text((row + 1).toString()),
                      title: Text(item.title),
                      subtitle: Text(item.artist),
                      onTap: () => onSelect?.call(row),
                      trailing: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: state.canRemove(row)
                            ? () => controller.remove(row)
                            : null,
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

class LyricsPage extends StatefulWidget {
  const LyricsPage({
    super.key,
    required this.controller,
    this.track,
    this.onSeek,
  });

  final LyricsController controller;
  final Track? track;
  final ValueChanged<Duration>? onSeek;

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  @override
  void initState() {
    super.initState();
    final Track? track = widget.track;
    if (track != null) {
      widget.controller.load(track);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, _) {
        final LyricsController controller = widget.controller;
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.track?.title ?? '歌词'),
            leading: IconButton(
              key: const ValueKey<String>('lyrics.back'),
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            actions: <Widget>[
              if (controller.isLoading)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
          body: _buildBody(controller),
        );
      },
    );
  }

  Widget _buildBody(LyricsController controller) {
    if (controller.isLoading) {
      return const Center(child: Text('正在读取歌词'));
    }
    if (controller.errorMessage != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(controller.errorMessage ?? '歌词载入失败'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () {
                final Track? track = widget.track;
                if (track != null) {
                  controller.retry();
                }
              },
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (!controller.hasTiming) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Text(controller.plainText.isEmpty ? '暂无歌词' : controller.plainText),
      );
    }
    return ListView.builder(
      key: const ValueKey<String>('lyrics.lines'),
      itemCount: controller.lines.length,
      itemBuilder: (BuildContext context, int row) {
        final LyricLine line = controller.lines[row];
        final bool active = row == controller.activeIndex;
        return ListTile(
          key: ValueKey<String>('lyrics.line.' + row.toString()),
          selected: active,
          title: Text(
            line.text,
            style: active ? const TextStyle(fontWeight: FontWeight.w600) : null,
          ),
          subtitle: line.translation.isEmpty ? null : Text(line.translation),
          onTap: () {
            final Duration? seek = controller.seekPositionForLine(row);
            if (seek != null) {
              widget.onSeek?.call(seek);
            }
          },
        );
      },
    );
  }
}
