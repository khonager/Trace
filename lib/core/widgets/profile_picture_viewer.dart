import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// An image-sized popup with a screen-sized gesture surface.
class ProfilePictureViewer extends StatelessWidget {
  const ProfilePictureViewer({
    super.key,
    required this.name,
    required this.image,
    required this.downloadAction,
    this.thumbnail,
    this.cachedThumbnail,
    this.imageKey,
  });

  final String name;
  final Future<Uint8List> image;
  final Future<Uint8List>? thumbnail;
  final Uint8List? cachedThumbnail;
  final Widget downloadAction;
  final Key? imageKey;

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: image,
    builder: (context, original) => FutureBuilder<Uint8List>(
      future: thumbnail,
      initialData: cachedThumbnail,
      builder: (context, preview) => _PictureCanvas(
        bytes: original.data ?? preview.data,
        name: name,
        downloadAction: downloadAction,
        imageKey: imageKey,
        status: original.hasData
            ? null
            : original.hasError
            ? 'Could not load the full-size picture.'
            : 'Loading full-size picture…',
      ),
    ),
  );
}

class _PictureCanvas extends StatefulWidget {
  const _PictureCanvas({
    required this.bytes,
    required this.name,
    required this.downloadAction,
    required this.imageKey,
    required this.status,
  });

  final Uint8List? bytes;
  final String name;
  final Widget downloadAction;
  final Key? imageKey;
  final String? status;

  @override
  State<_PictureCanvas> createState() => _PictureCanvasState();
}

class _PictureCanvasState extends State<_PictureCanvas> {
  final _transform = TransformationController();
  ImageStream? _stream;
  ImageStreamListener? _listener;
  Size? _pixels;
  bool _decodeFailed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _PictureCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) {
      _transform.value = Matrix4.identity();
      _resolve();
    }
  }

  void _resolve() {
    final previous = _listener;
    if (previous != null) _stream?.removeListener(previous);
    _pixels = null;
    _decodeFailed = false;
    final bytes = widget.bytes;
    if (bytes == null) return;
    _stream = MemoryImage(
      bytes,
    ).resolve(createLocalImageConfiguration(context));
    _listener = ImageStreamListener(
      (info, synchronous) {
        final pixels = Size(
          info.image.width.toDouble(),
          info.image.height.toDouble(),
        );
        info.dispose();
        if (synchronous) {
          _pixels = pixels;
        } else if (mounted) {
          setState(() => _pixels = pixels);
        }
      },
      onError: (Object error, StackTrace? stack) {
        if (mounted) setState(() => _decodeFailed = true);
      },
    );
    _stream!.addListener(_listener!);
  }

  @override
  void dispose() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final screen = constraints.biggest;
        final pixels = _pixels ?? const Size(1, 1);
        final available = Size(
          math.min(760, math.max(1, screen.width - 32)),
          math.min(780, math.max(1, screen.height - 112)),
        );
        final fitted = applyBoxFit(
          BoxFit.contain,
          pixels,
          available,
        ).destination;
        // At the limit, one source pixel spans the longer screen dimension.
        // Logical units cancel out, so this also works on high-DPI devices.
        final maxScale = math.max(
          1.0,
          math.max(screen.width, screen.height) * pixels.width / fitted.width,
        );
        final imageRect = Rect.fromCenter(
          center: Offset(screen.width / 2, screen.height / 2 + 24),
          width: fitted.width,
          height: fitted.height,
        );
        final toolbarWidth = math.min(
          screen.width - 16,
          math.max(300.0, fitted.width),
        );
        return Material(
          type: MaterialType.transparency,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: GestureDetector(
                  onTapUp: (details) {
                    final scene = _transform.toScene(details.localPosition);
                    if (!imageRect.contains(scene)) Navigator.pop(context);
                  },
                  child: InteractiveViewer(
                    transformationController: _transform,
                    clipBehavior: Clip.none,
                    boundaryMargin: const EdgeInsets.all(double.infinity),
                    minScale: .5,
                    maxScale: maxScale,
                    child: SizedBox.fromSize(
                      size: screen,
                      child: Stack(
                        children: [
                          Positioned.fromRect(
                            rect: imageRect,
                            child: widget.bytes == null || _decodeFailed
                                ? const SizedBox.shrink()
                                : AnimatedBuilder(
                                    animation: _transform,
                                    builder: (context, _) => Image.memory(
                                      widget.bytes!,
                                      key: widget.imageKey,
                                      fit: BoxFit.contain,
                                      filterQuality:
                                          _transform.value.getMaxScaleOnAxis() *
                                                  fitted.width >
                                              pixels.width
                                          ? FilterQuality.none
                                          : FilterQuality.medium,
                                      errorBuilder: (_, _, _) =>
                                          const SizedBox.shrink(),
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: math.max(8, imageRect.top - 56),
                left: (screen.width - toolbarWidth) / 2,
                width: toolbarWidth,
                child: Material(
                  elevation: 4,
                  borderRadius: BorderRadius.circular(16),
                  child: Row(
                    children: [
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          '${widget.name} profile picture',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      widget.downloadAction,
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
              ),
              if (_decodeFailed || widget.status != null)
                Positioned(
                  bottom: 16,
                  left: 16,
                  right: 16,
                  child: Center(
                    child: Material(
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          _decodeFailed
                              ? 'This image format cannot be displayed.'
                              : widget.status!,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}
