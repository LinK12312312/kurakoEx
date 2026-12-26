import 'dart:math' as math;

import 'package:flutter/foundation.dart' show clampDouble;
import 'package:flutter/physics.dart' show Simulation, SpringDescription, SpringSimulation;
import 'package:material_ui/material_ui.dart';

/// App-wide [ScrollBehavior] replacing Flutter 3.41's Impeller
/// `ImageFilter.shader` [StretchingOverscrollIndicator] on Android with a
/// pure-GPU-matrix [MatrixStretchingOverscrollIndicator].
///
/// On high-resolution / high-refresh tablets (e.g. 3840x2560 @ 144Hz), the
/// default shader-based stretch allocates multiple 38MB offscreen Vulkan
/// textures when a fast fling hits an edge, causing 30-40ms stalls and
/// sustained frame drops. Scaling with a plain `Transform` (no `filterQuality`)
/// keeps the tactile edge stretch with zero `saveLayer` or offscreen allocation.
class KurakoScrollBehavior extends MaterialScrollBehavior {
  const KurakoScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    switch (getPlatform(context)) {
      case TargetPlatform.iOS:
      case TargetPlatform.linux:
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
        return child;
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
        return MatrixStretchingOverscrollIndicator(
          axisDirection: details.direction,
          clipBehavior: details.decorationClipBehavior ?? Clip.hardEdge,
          child: child,
        );
    }
  }
}

/// Lightweight matrix-only stretching overscroll indicator.
///
/// Applies a subtle axis-aligned scale [Transform] with `filterQuality: null`
/// so Impeller/Skia folds the stretch directly into the draw matrix without
/// allocating an offscreen `saveLayer` texture.
class MatrixStretchingOverscrollIndicator extends StatefulWidget {
  const MatrixStretchingOverscrollIndicator({
    super.key,
    required this.axisDirection,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.clipBehavior = Clip.hardEdge,
    this.child,
  });

  final AxisDirection axisDirection;
  final ScrollNotificationPredicate notificationPredicate;
  final Clip clipBehavior;
  final Widget? child;

  Axis get axis => axisDirectionToAxis(axisDirection);

  @override
  State<MatrixStretchingOverscrollIndicator> createState() =>
      _MatrixStretchingOverscrollIndicatorState();
}

class _MatrixStretchingOverscrollIndicatorState
    extends State<MatrixStretchingOverscrollIndicator>
    with TickerProviderStateMixin {
  static const double _settleThreshold = 0.0005;

  late final _MatrixStretchController _stretchController =
      _MatrixStretchController(vsync: this);
  ScrollNotification? _lastNotification;
  OverscrollNotification? _lastOverscrollNotification;
  double _totalOverscroll = 0.0;
  bool _accepted = true;

  bool _handleScrollNotification(ScrollNotification notification) {
    if (!widget.notificationPredicate(notification)) {
      return false;
    }
    if (notification.metrics.axis != widget.axis) {
      return false;
    }
    if (notification is ScrollStartNotification) {
      _accepted = true;
      _totalOverscroll = 0.0;
    } else if (notification is OverscrollNotification) {
      _lastOverscrollNotification = notification;
      if (_lastNotification is! OverscrollNotification) {
        final confirmation = _KurakoOverscrollIndicatorNotification(
          leading: notification.overscroll < 0.0,
        );
        confirmation.dispatch(context);
        _accepted = confirmation.isAccepted;
      }
      if (_accepted) {
        _totalOverscroll += notification.overscroll;
        if (notification.velocity != 0.0) {
          _stretchController.absorbImpact(notification.velocity);
        } else if (notification.overscroll != 0.0 &&
            notification.dragDetails != null) {
          final viewportDimension = notification.metrics.viewportDimension;
          if (viewportDimension > 0) {
            final distanceForPull = clampDouble(
              _totalOverscroll / viewportDimension,
              -1.0,
              1.0,
            );
            _stretchController.pull(distanceForPull);
          }
        }
      }
    } else if (notification is ScrollEndNotification) {
      double velocity = switch (widget.axis) {
        Axis.vertical =>
          notification.dragDetails?.velocity.pixelsPerSecond.dy ?? 0.0,
        Axis.horizontal =>
          notification.dragDetails?.velocity.pixelsPerSecond.dx ?? 0.0,
      };
      if (notification.metrics.axisDirection == AxisDirection.left ||
          notification.metrics.axisDirection == AxisDirection.up) {
        velocity = -velocity;
      }
      _totalOverscroll = 0.0;
      if (_accepted) {
        _stretchController.scrollEnd(velocity);
      }
    } else if (notification is ScrollUpdateNotification) {
      _totalOverscroll = 0.0;
      _stretchController.scrollEnd(0.0);
    }
    _lastNotification = notification;
    return false;
  }

  AlignmentGeometry _alignmentFor(double overscroll, TextDirection direction) {
    final isForward = overscroll > 0;
    if (widget.axis == Axis.vertical) {
      return isForward
          ? AlignmentDirectional.topCenter
          : AlignmentDirectional.bottomCenter;
    }
    if (direction == TextDirection.rtl) {
      return isForward
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart;
    }
    return isForward
        ? AlignmentDirectional.centerStart
        : AlignmentDirectional.centerEnd;
  }

  @override
  void dispose() {
    _stretchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: AnimatedBuilder(
        animation: _stretchController,
        child: widget.child ?? const SizedBox.shrink(),
        builder: (context, child) {
          final stretch = _stretchController.overscroll;
          if (stretch.abs() < _settleThreshold) {
            return child!;
          }

          double overscroll = -stretch;
          if (widget.axisDirection == AxisDirection.up ||
              widget.axisDirection == AxisDirection.left) {
            overscroll = -overscroll;
          }

          final double mainAxisSize = switch (widget.axis) {
            Axis.horizontal => MediaQuery.widthOf(context),
            Axis.vertical => MediaQuery.heightOf(context),
          };
          final double viewportDimension =
              _lastOverscrollNotification?.metrics.viewportDimension ??
              mainAxisSize;

          final double scale = 1.0 + overscroll.abs();
          final (double sx, double sy) = switch (widget.axis) {
            Axis.horizontal => (scale, 1.0),
            Axis.vertical => (1.0, scale),
          };

          // IMPORTANT: Leave filterQuality omitted (null) so Flutter folds the
          // matrix into the draw transform instead of inserting an
          // ImageFilterLayer (saveLayer) backed by a full-screen GPU texture.
          final Widget transformed = Transform(
            alignment: _alignmentFor(overscroll, Directionality.of(context)),
            transform: Matrix4.diagonal3Values(sx, sy, 1.0),
            child: child,
          );

          if (viewportDimension != mainAxisSize) {
            return ClipRect(
              clipBehavior: widget.clipBehavior,
              child: transformed,
            );
          }
          return transformed;
        },
      ),
    );
  }
}

class _KurakoOverscrollIndicatorNotification
    extends OverscrollIndicatorNotification {
  _KurakoOverscrollIndicatorNotification({required super.leading});

  bool get isAccepted => accepted;
}

class _MatrixStretchController extends Listenable {
  _MatrixStretchController({required this.vsync});

  final TickerProvider vsync;
  final ValueNotifier<double> _overscrollNotifier = ValueNotifier<double>(0.0);
  AnimationController? _controller;
  double _interruptedOverscroll = 0.0;

  static const double _maxStretch = 0.045;
  static const double _exponentialScalar = math.e / 0.33;
  static const double _stretchIntensity = 0.016;
  static const double _flingVelocityFriction = 1 / 6000;
  static const double _absorbImpactVelocityFriction = 1 / 3000;
  static const double _maxFlingVelocity = 0.5;
  static const double _maxAbsorbImpactVelocity = 1.25;

  // Android EdgeEffect spring constants (ported with Flutter's time factor).
  static const double _kNaturalFrequency = 24.657;
  static const double _kDampingRatio = 0.98;
  static const double _kTimeCorrectionFactor = 0.8;
  static const double _kStiffness = _kNaturalFrequency * _kNaturalFrequency;
  static final SpringDescription _kStretchSpring =
      SpringDescription.withDampingRatio(
        mass: 1,
        stiffness: _kStiffness * _kTimeCorrectionFactor * _kTimeCorrectionFactor,
        ratio: _kDampingRatio,
      );

  double get overscroll => _overscrollNotifier.value;
  set overscroll(double value) {
    _overscrollNotifier.value = clampDouble(value, -_maxStretch, _maxStretch);
  }

  @override
  void addListener(VoidCallback listener) {
    _overscrollNotifier.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _overscrollNotifier.removeListener(listener);
  }

  SpringSimulation _createSimulation(double velocity) {
    return SpringSimulation(
      _kStretchSpring,
      overscroll,
      0.0,
      velocity * _kTimeCorrectionFactor,
    );
  }

  void absorbImpact(double velocity) {
    if (velocity == 0.0) return;
    final scaled = clampDouble(
      velocity * _absorbImpactVelocityFriction,
      -_maxAbsorbImpactVelocity,
      _maxAbsorbImpactVelocity,
    );
    _animate(_createSimulation(scaled));
  }

  void scrollEnd(double velocity) {
    if (velocity == 0.0 && overscroll == 0.0) return;
    final scaled = clampDouble(
      -(velocity * _flingVelocityFriction),
      -_maxFlingVelocity,
      _maxFlingVelocity,
    );
    if (_controller == null) {
      _animate(_createSimulation(scaled));
    }
  }

  void _animate(Simulation simulation) {
    final oldController = _controller;
    final controller = AnimationController.unbounded(vsync: vsync);
    _controller = controller;
    controller.addListener(() {
      if (_controller != controller) return;
      overscroll = controller.value;
    });
    controller.animateWith(simulation).whenComplete(() {
      if (_controller != controller) return;
      overscroll = 0.0;
      _interruptedOverscroll = 0.0;
      controller.dispose();
      _controller = null;
    });
    oldController?.dispose();
  }

  void pull(double normalizedOverscroll) {
    final oldController = _controller;
    if (oldController != null) {
      _interruptedOverscroll = oldController.value;
      _controller = null;
      oldController.dispose();
    }
    final absDistance = normalizedOverscroll.abs();
    final linear = _stretchIntensity * absDistance;
    final exponential =
        _stretchIntensity * (1 - math.exp(-absDistance * _exponentialScalar));
    overscroll =
        normalizedOverscroll.sign * (linear + exponential) +
        _interruptedOverscroll;
  }

  void dispose() {
    _controller?.dispose();
    _controller = null;
    _overscrollNotifier.dispose();
  }
}
