import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';
import '../services/bangumi_mirror.dart';
import '../services/cover_repository.dart';

final coverRepositoryProvider = Provider<CoverRepository>(
  (ref) => CoverRepository.instance,
);

/// Whether a successful load should start the one-time cover reveal animation.
bool coverLoadNeedsFade({
  required bool fadeIn,
  required bool hasShownLoadedImage,
}) => fadeIn && !hasShownLoadedImage;

class CoverImage extends ConsumerWidget {
  final String? url;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final int? cacheWidth;
  final FilterQuality filterQuality;
  final double? preBlurSigma;
  final bool fadeIn;
  final bool waitForRouteTransition;

  const CoverImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.cacheWidth,
    this.filterQuality = FilterQuality.medium,
    this.preBlurSigma,
    this.fadeIn = false,
    this.waitForRouteTransition = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final raw = url;
    if (raw == null || raw.isEmpty) {
      return _fallback(context, Icons.image_not_supported_outlined);
    }
    if (!raw.startsWith('http')) {
      final sigma = preBlurSigma;
      if (sigma != null && sigma > 0) {
        return Image(
          image: _PreBlurredFileImage(
            raw,
            cacheWidth: cacheWidth,
            sigma: sigma,
          ),
          fit: fit,
          alignment: alignment,
          filterQuality: filterQuality,
          gaplessPlayback: true,
          errorBuilder: (context, _, _) =>
              _fallback(context, Icons.broken_image_outlined),
        );
      }
      return Image.file(
        File(raw),
        fit: fit,
        alignment: alignment,
        cacheWidth: cacheWidth,
        filterQuality: filterQuality,
        gaplessPlayback: true,
        errorBuilder: (context, _, _) =>
            _fallback(context, Icons.broken_image_outlined),
      );
    }
    final service = BangumiMirrorService.instance;
    final mirror = ref.watch(bangumiMirrorStatusProvider).enabled;
    final selected = normalizeBangumiCoverUrl(
      raw,
      mirror: mirror,
      mirrorHost: BangumiMirrorService.instance.imageHost,
    );
    return _RepositoryCover(
      key: ValueKey(coverIdentity(raw)),
      repository: ref.watch(coverRepositoryProvider),
      url: selected,
      headers: service.headersForCover(selected),
      fit: fit,
      alignment: alignment,
      cacheWidth: cacheWidth,
      filterQuality: filterQuality,
      preBlurSigma: preBlurSigma,
      fadeIn: fadeIn,
      waitForRouteTransition: waitForRouteTransition,
    );
  }
}

Widget _fallback(BuildContext context, IconData icon) => ColoredBox(
  color: Theme.of(context).colorScheme.surfaceContainerHighest,
  child: Icon(icon, color: Theme.of(context).colorScheme.onSurfaceVariant),
);

class _RepositoryCover extends StatefulWidget {
  final CoverRepository repository;
  final String url;
  final Map<String, String> headers;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final int? cacheWidth;
  final FilterQuality filterQuality;
  final double? preBlurSigma;
  final bool fadeIn;
  final bool waitForRouteTransition;
  const _RepositoryCover({
    super.key,
    required this.repository,
    required this.url,
    required this.headers,
    required this.fit,
    required this.alignment,
    required this.cacheWidth,
    required this.filterQuality,
    required this.preBlurSigma,
    required this.fadeIn,
    required this.waitForRouteTransition,
  });

  @override
  State<_RepositoryCover> createState() => _RepositoryCoverState();
}

class _RepositoryCoverState extends State<_RepositoryCover> {
  Uint8List? _bytes;
  bool _failed = false;
  bool _revealed = true;
  bool _hasShownLoadedImage = false;
  int _generation = 0;
  // Held while the page-push transition is still running. FadeForwards
  // snapshots the incoming route, so a fade played during the push is frozen
  // and the image appears abruptly when the snapshot is released.
  bool _heldByRoute = false;
  Animation<double>? _heldAnimation;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_RepositoryCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.repository != widget.repository ||
        !mapEquals(oldWidget.headers, widget.headers) ||
        oldWidget.fadeIn != widget.fadeIn) {
      _load();
    }
  }

  @override
  void dispose() {
    _releaseRouteHold(notify: false);
    super.dispose();
  }

  void _releaseRouteHold({required bool notify}) {
    _heldAnimation?.removeStatusListener(_onHeldRouteStatus);
    _heldAnimation = null;
    if (_heldByRoute && notify && mounted) {
      setState(() => _heldByRoute = false);
    } else {
      _heldByRoute = false;
    }
  }

  void _onHeldRouteStatus(AnimationStatus status) {
    if (status.isAnimating) return;
    _releaseRouteHold(notify: true);
  }

  /// Called when a frame that was not available synchronously has just been
  /// decoded. If the route is still animating, keep the image transparent until
  /// the transition ends so the fade is actually visible.
  void _holdForRouteIfAnimating() {
    if (!widget.waitForRouteTransition || _heldAnimation != null) return;
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || !animation.isAnimating) return;
    _heldAnimation = animation;
    animation.addStatusListener(_onHeldRouteStatus);
    // The frame builder runs during build, so apply the hold on the next tick.
    _heldByRoute = true;
  }

  void _load() {
    final generation = ++_generation;
    final cached = widget.repository.peek(widget.url);
    if (cached != null) {
      // Match the 1.1.1 cache behavior: bytes already resident in memory are
      // painted immediately and must not replay a reveal transition.
      _bytes = cached;
      _failed = false;
      _revealed = true;
      _hasShownLoadedImage = true;
      return;
    }
    _bytes = null;
    _failed = false;
    _revealed = !widget.fadeIn;
    final url = widget.url;
    widget.repository
        .load(url, widget.headers)
        .then(
          (bytes) {
            unawaited(_showLoadedBytes(bytes, generation));
          },
          onError: (Object error) {
            if (!mounted || generation != _generation) return;
            if (Uri.tryParse(url)?.host ==
                BangumiMirrorService.instance.imageHost) {
              BangumiMirrorService.instance.reportCoverFailure();
            }
            setState(() => _failed = true);
          },
        );
  }

  Future<void> _showLoadedBytes(Uint8List bytes, int generation) async {
    if (!mounted || generation != _generation) return;
    // Only asynchronous repository loads reach this path. The first completed
    // load reveals smoothly instead of flashing the backdrop into place.
    final needsFade = coverLoadNeedsFade(
      fadeIn: widget.fadeIn,
      hasShownLoadedImage: _hasShownLoadedImage,
    );
    setState(() {
      _bytes = bytes;
      _failed = false;
      _hasShownLoadedImage = true;
      _revealed = !needsFade;
    });
    if (!needsFade) return;
    if (widget.waitForRouteTransition) {
      await _waitForRouteTransition();
      if (!mounted || generation != _generation) return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _generation) return;
      setState(() => _revealed = true);
    });
  }

  Future<void> _waitForRouteTransition() {
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.isCompleted) return Future.value();
    final done = Completer<void>();
    void listener(AnimationStatus status) {
      if (status.isAnimating) return;
      animation.removeStatusListener(listener);
      if (!done.isCompleted) done.complete();
    }

    animation.addStatusListener(listener);
    if (!animation.isAnimating) listener(animation.status);
    return done.future;
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) {
      return _failed
          ? _fallback(context, Icons.broken_image_outlined)
          : ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            );
    }
    final sigma = widget.preBlurSigma;
    final ImageProvider provider = (sigma != null && sigma > 0)
        ? _PreBlurredMemoryImage(
            bytes,
            cacheWidth: widget.cacheWidth,
            sigma: sigma,
          )
        : ResizeImage.resizeIfNeeded(
            widget.cacheWidth,
            null,
            MemoryImage(bytes),
          );
    return Image(
      image: provider,
      fit: widget.fit,
      alignment: widget.alignment,
      filterQuality: widget.filterQuality,
      gaplessPlayback: true,
      frameBuilder: !widget.fadeIn
          ? null
          : (context, child, frame, wasSynchronouslyLoaded) {
              // Bytes already in memory still go through an asynchronous decode when
              // the resized image is not in Flutter's ImageCache. Hold the image
              // transparent until the first decoded frame exists, then fade it in;
              // a synchronously available frame is painted at once.
              final decoded = frame != null || wasSynchronouslyLoaded;
              if (frame != null && !wasSynchronouslyLoaded && widget.fadeIn) {
                _holdForRouteIfAnimating();
              }
              return AnimatedOpacity(
                opacity: widget.fadeIn && (!_revealed || !decoded || _heldByRoute)
                    ? 0
                    : 1,
                // The detail backdrop is a dim, blurred image, so a short
                // ease-out reads as a pop. A longer, even ramp is visible.
                duration: const Duration(milliseconds: 450),
                curve: Curves.easeInOutCubic,
                child: child,
              );
            },
      errorBuilder: (context, _, _) =>
          _fallback(context, Icons.broken_image_outlined),
    );
  }
}

/// Decodes [bytes] once at [targetWidth] and bakes a Gaussian blur directly
/// into an offscreen [ui.Image] so Flutter's [ImageCache] serves the blurred
/// result with zero per-frame `ImageFilter.blur` or `saveLayer` overhead.
Future<ImageInfo> _decodeAndPreBlur(
  Uint8List bytes, {
  required int? targetWidth,
  required double sigma,
}) async {
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: targetWidth,
  );
  ui.FrameInfo? frame;
  ui.Picture? picture;
  try {
    frame = await codec.getNextFrame();
    final src = frame.image;
    final w = src.width;
    final h = src.height;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    );
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..imageFilter = ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: TileMode.clamp,
      );
    canvas.drawImage(src, Offset.zero, paint);
    picture = recorder.endRecording();
    final blurred = await picture.toImage(w, h);
    return ImageInfo(image: blurred, scale: 1.0);
  } finally {
    picture?.dispose();
    frame?.image.dispose();
    codec.dispose();
  }
}

class _PreBlurredMemoryImage extends ImageProvider<_PreBlurredMemoryImage> {
  const _PreBlurredMemoryImage(
    this.bytes, {
    required this.cacheWidth,
    required this.sigma,
  });

  final Uint8List bytes;
  final int? cacheWidth;
  final double sigma;

  @override
  Future<_PreBlurredMemoryImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_PreBlurredMemoryImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _PreBlurredMemoryImage key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      _decodeAndPreBlur(
        key.bytes,
        targetWidth: key.cacheWidth,
        sigma: key.sigma,
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _PreBlurredMemoryImage &&
            other.bytes == bytes &&
            other.cacheWidth == cacheWidth &&
            other.sigma == sigma;
  }

  @override
  int get hashCode => Object.hash(bytes, cacheWidth, sigma);
}

class _PreBlurredFileImage extends ImageProvider<_PreBlurredFileImage> {
  const _PreBlurredFileImage(
    this.path, {
    required this.cacheWidth,
    required this.sigma,
  });

  final String path;
  final int? cacheWidth;
  final double sigma;

  @override
  Future<_PreBlurredFileImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_PreBlurredFileImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _PreBlurredFileImage key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(() async {
      final bytes = await File(key.path).readAsBytes();
      return _decodeAndPreBlur(
        bytes,
        targetWidth: key.cacheWidth,
        sigma: key.sigma,
      );
    }());
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _PreBlurredFileImage &&
            other.path == path &&
            other.cacheWidth == cacheWidth &&
            other.sigma == sigma;
  }

  @override
  int get hashCode => Object.hash(path, cacheWidth, sigma);
}
