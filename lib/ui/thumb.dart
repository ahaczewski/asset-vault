import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';

import '../app/app_state.dart';
import '../app/thumbs.dart';

/// An asset image from the thumbnail disk cache, decoded at [decodeWidth]
/// physical pixels. Shows a placeholder until the file is there. While the
/// grid scrolls fast, downloads are deferred until it slows down.
class ThumbImage extends StatefulWidget {
  const ThumbImage({
    super.key,
    required this.url,
    required this.decodeWidth,
    this.fit = BoxFit.cover,
  });

  final String? url;
  final int decodeWidth;
  final BoxFit fit;

  @override
  State<ThumbImage> createState() => _ThumbImageState();
}

class _ThumbImageState extends State<ThumbImage> {
  File? _file;
  ThumbRequest? _request;
  bool _failed = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _start();
  }

  @override
  void didUpdateWidget(ThumbImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _request?.cancel();
      _request = null;
      _file = null;
      _failed = false;
      _start();
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _start() {
    final url = widget.url;
    if (url == null || !mounted) return;
    final cache = AppScope.of(context).thumbs;
    _file = cache.cached(url);
    if (_file != null) return;
    if (Scrollable.recommendDeferredLoadingForContext(context)) {
      SchedulerBinding.instance.scheduleFrameCallback((_) {
        if (mounted && _request == null && widget.url == url) _start();
      });
      return;
    }
    _request = cache.request(url, (file) {
      if (!mounted) return;
      setState(() {
        _request = null;
        _file = file;
        _failed = file == null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: _failed
          ? const Center(child: Icon(Icons.broken_image_outlined))
          : null,
    );
    if (file == null) return placeholder;
    return Image(
      image: ResizeImage(
        FileImage(file),
        width: widget.decodeWidth,
        policy: ResizeImagePolicy.fit,
      ),
      fit: widget.fit,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      frameBuilder: (context, child, frame, _) =>
          frame == null ? placeholder : child,
      errorBuilder: (context, _, _) => placeholder,
    );
  }
}
