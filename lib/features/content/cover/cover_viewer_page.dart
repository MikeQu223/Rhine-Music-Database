import 'package:flutter/material.dart';

import 'cover_transform.dart';

enum CoverSide { front, back }

/// 普通封面查看页：正面/背面、单指旋转、双指缩放与平移。
///
/// 不接入 scene API，也不显示任何 3D 替代物；主视觉 3D 仍等待 M0.5。
class CoverViewerPage extends StatefulWidget {
  const CoverViewerPage({
    super.key,
    required this.title,
    this.subtitle = '',
    this.image,
    this.backDescription = '',
    this.controller,
    this.onBack,
  });

  final String title;
  final String subtitle;
  final ImageProvider? image;
  final String backDescription;
  final CoverViewerController? controller;
  final VoidCallback? onBack;

  @override
  State<CoverViewerPage> createState() => _CoverViewerPageState();
}

class _CoverViewerPageState extends State<CoverViewerPage> {
  late final CoverViewerController _controller;
  late final bool _ownsController;
  CoverSide _side = CoverSide.front;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? CoverViewerController();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          key: const ValueKey('cover-back-button'),
          onPressed: widget.onBack ?? () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: <Widget>[
          IconButton(
            key: const ValueKey('cover-toggle-side'),
            tooltip: _side == CoverSide.front ? '查看背面' : '查看正面',
            onPressed: () => setState(
              () => _side = _side == CoverSide.front ? CoverSide.back : CoverSide.front,
            ),
            icon: Icon(_side == CoverSide.front ? Icons.flip : Icons.album),
          ),
          IconButton(
            key: const ValueKey('cover-reset'),
            tooltip: '重置',
            onPressed: _controller.reset,
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          _controller.updateViewport(size);
          return Stack(
            children: <Widget>[
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey('cover-gesture'),
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: _controller.toggleZoom,
                  onScaleStart: _controller.handleScaleStart,
                  onScaleUpdate: _controller.handleScaleUpdate,
                  onScaleEnd: _controller.handleScaleEnd,
                  child: Center(
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) {
                        final transform = _controller.transform;
                        return Transform(
                          alignment: Alignment.center,
                          transform: Matrix4.identity()
                            ..translate(transform.offset.dx, transform.offset.dy)
                            ..rotateZ(transform.rotation)
                            ..scale(transform.scale),
                          child: _side == CoverSide.front
                              ? _front(size)
                              : _back(size, theme),
                        );
                      },
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 24,
                child: Text(
                  '单指旋转 · 双指缩放 · 双指平移',
                  key: const ValueKey('cover-hint'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _front(Size size) {
    final side = size.shortestSide * 0.78;
    return Container(
      key: const ValueKey('cover-front'),
      width: side,
      height: side,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: <Color>[Color(0xFF2C2C34), Color(0xFF121216)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: widget.image == null
          ? const Icon(Icons.album, size: 72, color: Colors.white70)
          : Image(image: widget.image!, fit: BoxFit.cover),
    );
  }

  Widget _back(Size size, ThemeData theme) {
    final side = size.shortestSide * 0.78;
    return Container(
      key: const ValueKey('cover-back-face'),
      width: side,
      height: side,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF141418),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Text(widget.title, style: const TextStyle(color: Colors.white, fontSize: 20)),
          const SizedBox(height: 6),
          Text(
            widget.subtitle.isEmpty ? '封面背面' : widget.subtitle,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (widget.backDescription.isNotEmpty)
            Expanded(
              child: SingleChildScrollView(
                child: Text(
                  widget.backDescription,
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ),
            ),
        ],
      ),
    );
  }
}