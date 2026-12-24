import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../app/theme/app_colors.dart';
import '../../core/location/citiride_route.dart';
import '../../features/ride/domain/live_ride.dart';
import 'citiride_google_map.dart';
import 'citiride_location_status_pulse.dart';
import 'compatible_svg_picture.dart';

class CitirideLiveRouteMap extends StatefulWidget {
  const CitirideLiveRouteMap({
    super.key,
    required this.fallbackSemanticsLabel,
    required this.routeSemanticsLabel,
    this.route,
    this.showCars = false,
    this.showPickupPulse = false,
    this.showPickupMarker = true,
    this.showDestinationMarker = true,
    this.pickupLabelBuilder,
    this.destinationLabelBuilder,
    this.vehicleProgress,
    this.vehiclePosition,
    this.vehicleHeading,
    this.vehicleMarkerAsset = 'assets/images/car.png',
    this.vehicleMarkerWidth = 50,
    this.vehicleMarkerHeight = 61,
    this.cameraBoundsPadding = 104,
    this.fitRouteInView = true,
    this.followVehicle = false,
    this.cameraFocus,
    this.cameraZoom,
    this.mapPadding = EdgeInsets.zero,
    this.nearbyDrivers = const [],
    this.scrollGesturesEnabled = true,
    this.zoomGesturesEnabled = true,
    this.rotateGesturesEnabled = true,
    this.onMapTap,
    this.onCameraMove,
    this.onCameraIdle,
  });

  final String fallbackSemanticsLabel;
  final String routeSemanticsLabel;
  final CitirideRoute? route;
  final bool showCars;
  final bool showPickupPulse;
  final bool showPickupMarker;
  final bool showDestinationMarker;
  final String Function(CitirideRoute route)? pickupLabelBuilder;
  final String Function(CitirideRoute route)? destinationLabelBuilder;
  final double? vehicleProgress;

  /// Real nearby driver positions from Firestore.
  final List<NearbyDriver> nearbyDrivers;

  /// Absolute GPS for the assigned driver (preferred over [vehicleProgress]).
  final LatLng? vehiclePosition;
  final double? vehicleHeading;
  final String vehicleMarkerAsset;
  final double vehicleMarkerWidth;
  final double vehicleMarkerHeight;
  final double cameraBoundsPadding;

  /// When false, route updates do not re-fit/recenter the camera (used while
  /// the rider is manually positioning pickup under the center pin).
  final bool fitRouteInView;

  /// Moves the camera with the animated vehicle marker when enabled. The
  /// default keeps the full active route visible for rider context.
  final bool followVehicle;

  /// Optional camera target. Pickup selection uses the pickup point so the
  /// center pin sits on the route start instead of the destination/midpoint.
  final LatLng? cameraFocus;
  final double? cameraZoom;
  final EdgeInsets mapPadding;
  final ValueChanged<LatLng>? onMapTap;
  final ValueChanged<CameraPosition>? onCameraMove;
  final VoidCallback? onCameraIdle;

  /// Matching sheets sit over this map. They can opt out of map gestures so a
  /// vertical swipe stays a sheet/screen gesture instead of panning the map.
  final bool scrollGesturesEnabled;
  final bool zoomGesturesEnabled;
  final bool rotateGesturesEnabled;

  static const designSize = Size(390, 844);
  @override
  State<CitirideLiveRouteMap> createState() => _CitirideLiveRouteMapState();
}

class _CitirideLiveRouteMapState extends State<CitirideLiveRouteMap>
    with SingleTickerProviderStateMixin {
  Future<_RouteMarkerIcons>? _markerIcons;
  GoogleMapController? _mapController;
  Offset? _pickupScreen;
  Offset? _destinationScreen;
  int _overlayGeneration = 0;
  late final AnimationController _vehicleAnimation;
  LatLng? _displayVehiclePosition;
  double? _displayVehicleHeading;
  LatLng? _vehicleFrom;
  LatLng? _vehicleTo;
  double _vehicleHeadingFrom = 0;
  double _vehicleHeadingTo = 0;
  CitirideRoute? _vehicleAnimationRoute;
  double? _vehicleRouteFromDistance;
  double? _vehicleRouteToDistance;

  @override
  void initState() {
    super.initState();
    final initialProjection = widget.vehiclePosition == null
        ? null
        : widget.route?.project(widget.vehiclePosition!);
    _displayVehiclePosition = initialProjection?.position ?? widget.vehiclePosition;
    _displayVehicleHeading =
        initialProjection?.heading ?? widget.vehicleHeading;
    _vehicleAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..addListener(_advanceVehicleAnimation);
    _loadMarkerIcons();
  }

  @override
  void didUpdateWidget(covariant CitirideLiveRouteMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.vehiclePosition != oldWidget.vehiclePosition ||
        widget.vehicleHeading != oldWidget.vehicleHeading ||
        (widget.route != oldWidget.route && widget.vehiclePosition != null)) {
      _animateVehicleTo(widget.vehiclePosition, widget.vehicleHeading);
    }
    final needsVehicleMarker =
        widget.vehicleProgress != null ||
        widget.vehiclePosition != null ||
        (widget.showCars && widget.nearbyDrivers.isNotEmpty);
    final previouslyNeededVehicleMarker =
        oldWidget.vehicleProgress != null ||
        oldWidget.vehiclePosition != null ||
        (oldWidget.showCars && oldWidget.nearbyDrivers.isNotEmpty);

    if (widget.showCars != oldWidget.showCars ||
        widget.vehicleMarkerAsset != oldWidget.vehicleMarkerAsset ||
        widget.vehicleMarkerWidth != oldWidget.vehicleMarkerWidth ||
        widget.vehicleMarkerHeight != oldWidget.vehicleMarkerHeight ||
        needsVehicleMarker != previouslyNeededVehicleMarker) {
      _loadMarkerIcons();
    }

    if (widget.route != oldWidget.route ||
        widget.cameraBoundsPadding != oldWidget.cameraBoundsPadding ||
        widget.fitRouteInView != oldWidget.fitRouteInView) {
      unawaited(_refreshOverlayPositions());
    }
  }

  @override
  void dispose() {
    _vehicleAnimation
      ..removeListener(_advanceVehicleAnimation)
      ..dispose();
    super.dispose();
  }

  void _animateVehicleTo(LatLng? next, double? nextHeading) {
    if (next == null) {
      _vehicleAnimation.stop();
      setState(() {
        _displayVehiclePosition = null;
        _displayVehicleHeading = null;
        _vehicleAnimationRoute = null;
        _vehicleRouteFromDistance = null;
        _vehicleRouteToDistance = null;
      });
      return;
    }

    final route = widget.route;
    final nextProjection = route?.project(next);
    final projectedNext = nextProjection?.position ?? next;
    final current = _displayVehiclePosition;
    final heading = _normalizeHeading(
      nextProjection?.heading ?? nextHeading ?? _displayVehicleHeading ?? 0,
    );
    if (current == null || _samePoint(current, projectedNext)) {
      _vehicleAnimation.stop();
      setState(() {
        _displayVehiclePosition = projectedNext;
        _displayVehicleHeading = heading;
        _vehicleAnimationRoute = null;
        _vehicleRouteFromDistance = null;
        _vehicleRouteToDistance = null;
      });
      return;
    }

    final currentProjection = route?.project(current);
    final canFollowRoute =
        route != null &&
        currentProjection != null &&
        nextProjection != null &&
        nextProjection.distanceFromStartMeters >=
            currentProjection.distanceFromStartMeters;
    _vehicleFrom = current;
    _vehicleTo = projectedNext;
    _vehicleHeadingFrom = _displayVehicleHeading ?? heading;
    _vehicleHeadingTo = heading;
    _vehicleAnimationRoute = canFollowRoute ? route : null;
    _vehicleRouteFromDistance =
        canFollowRoute ? currentProjection.distanceFromStartMeters : null;
    _vehicleRouteToDistance =
        canFollowRoute ? nextProjection.distanceFromStartMeters : null;
    final distance = _distanceMeters(current, projectedNext);
    _vehicleAnimation.duration = Duration(
      milliseconds: (700 + distance * 7).round().clamp(900, 2800).toInt(),
    );
    _vehicleAnimation.forward(from: 0);
  }

  void _advanceVehicleAnimation() {
    final from = _vehicleFrom;
    final to = _vehicleTo;
    if (!mounted || from == null || to == null) return;
    final t = Curves.easeOutCubic.transform(_vehicleAnimation.value);
    final route = _vehicleAnimationRoute;
    final fromRouteDistance = _vehicleRouteFromDistance;
    final toRouteDistance = _vehicleRouteToDistance;
    final position = route != null &&
            fromRouteDistance != null &&
            toRouteDistance != null
        ? route.pointAtDistance(
            fromRouteDistance + (toRouteDistance - fromRouteDistance) * t,
          )
        : LatLng(
            from.latitude + (to.latitude - from.latitude) * t,
            from.longitude + (to.longitude - from.longitude) * t,
          );
    setState(() {
      _displayVehiclePosition = position;
      _displayVehicleHeading = route?.headingAt(position) ??
          _interpolateHeading(_vehicleHeadingFrom, _vehicleHeadingTo, t);
    });
  }

  bool _samePoint(LatLng first, LatLng second) =>
      (first.latitude - second.latitude).abs() < 0.0000001 &&
      (first.longitude - second.longitude).abs() < 0.0000001;

  double _normalizeHeading(double value) => ((value % 360) + 360) % 360;

  double _interpolateHeading(double from, double to, double t) {
    final difference = ((to - from + 540) % 360) - 180;
    return _normalizeHeading(from + difference * t);
  }

  String _pickupLabel(CitirideRoute? route) {
    if (route == null) {
      return '';
    }
    return widget.pickupLabelBuilder?.call(route) ?? route.pickupEtaText;
  }

  String _destinationLabel(CitirideRoute? route) {
    if (route == null) {
      return '';
    }
    return widget.destinationLabelBuilder?.call(route) ?? route.arrivalText;
  }

  void _loadMarkerIcons() {
    final route = widget.route;
    if (route == null &&
        !widget.showCars &&
        widget.vehicleProgress == null &&
        widget.vehiclePosition == null) {
      _markerIcons = null;
      return;
    }

    _markerIcons = _RouteMarkerIcons.create(
      vehicleAssetName: widget.vehicleMarkerAsset,
      vehicleWidth: widget.vehicleMarkerWidth,
      vehicleHeight: widget.vehicleMarkerHeight,
    );
  }

  Future<void> _refreshOverlayPositions() async {
    final controller = _mapController;
    final route = widget.route;
    final generation = ++_overlayGeneration;
    if (controller == null || route == null || !mounted) {
      return;
    }

    try {
      final pickup = await controller.getScreenCoordinate(route.routeStart);
      final destination = await controller.getScreenCoordinate(route.routeEnd);
      if (!mounted || generation != _overlayGeneration) {
        return;
      }

      // Mobile SDKs return physical pixels; Flutter layout uses logical pixels.
      // The web implementation already returns CSS/logical pixels — don't scale.
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final scale = kIsWeb || dpr <= 0 ? 1.0 : dpr;

      setState(() {
        _pickupScreen = Offset(pickup.x / scale, pickup.y / scale);
        _destinationScreen = Offset(
          destination.x / scale,
          destination.y / scale,
        );
      });
    } on Object {
      // Projection can fail briefly while the map surface is resizing.
    }
  }

  void _handleMapCreated(GoogleMapController controller) {
    _mapController = controller;
    unawaited(_refreshOverlayPositions());
  }

  void _handleCameraMove(CameraPosition position) {
    widget.onCameraMove?.call(position);
    unawaited(_refreshOverlayPositions());
  }

  void _handleCameraIdle() {
    widget.onCameraIdle?.call();
    unawaited(_refreshOverlayPositions());
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    final markerPosition = _displayVehiclePosition;
    final markerHeading = markerPosition == null
        ? null
        : route?.headingAt(markerPosition) ?? _displayVehicleHeading ?? 0;
    final pickupLabel = _pickupLabel(route);
    final destinationLabel = _destinationLabel(route);
    // Screen-projected overlays need a live GoogleMap controller (mobile + web).
    final useMapOverlays = _mapController != null;
    final showPickupOverlay =
        useMapOverlays &&
        route != null &&
        (widget.showPickupMarker || widget.showPickupPulse);

    return Stack(
      fit: StackFit.expand,
      children: [
        FutureBuilder<_RouteMarkerIcons>(
          future: _markerIcons,
          builder: (context, snapshot) {
            final icons = snapshot.data;

            return CitirideGoogleMap(
              fallback: _FallbackRouteMap(
                route: route,
                showPickupPulse: widget.showPickupPulse,
                showDestinationMarker: widget.showDestinationMarker,
                routeSemanticsLabel: widget.routeSemanticsLabel,
                pickupLabel: pickupLabel,
                destinationLabel: widget.showDestinationMarker
                    ? destinationLabel
                    : '',
              ),
              fallbackSemanticsLabel: widget.fallbackSemanticsLabel,
              cameraTarget:
                  widget.followVehicle && _displayVehiclePosition != null
                  ? _displayVehiclePosition
                  : widget.cameraFocus ??
                        (widget.fitRouteInView
                            ? route?.center
                            : route?.routeStart),
              // A closer camera makes the active trip read as navigation,
              // rather than a static overview, while still leaving enough of
              // the road ahead visible.
              cameraZoom: widget.cameraZoom ??
                  (widget.followVehicle && _displayVehiclePosition != null
                      ? 16.5
                      : null),
              cameraBounds:
                  widget.fitRouteInView &&
                      (!widget.followVehicle ||
                          _displayVehiclePosition == null) &&
                      widget.cameraFocus == null
                  ? route?.latLngBounds
                  : null,
              cameraBoundsPadding: widget.cameraBoundsPadding,
              padding: widget.mapPadding,
              onMapCreated: _handleMapCreated,
              markers: {
                if (icons != null && markerPosition != null)
                  Marker(
                    markerId: const MarkerId('citiride-route-vehicle'),
                    position: markerPosition,
                    icon: icons.vehicle,
                    anchor: const Offset(0.5, 0.5),
                    flat: true,
                    rotation: _vehicleRotation(markerHeading ?? 0),
                    zIndexInt: 5,
                  ),
                if (route != null && icons != null) ...{
                  // Endpoint UI is rendered only by the projected Flutter
                  // overlays below. Mixing those with native Map markers is
                  // what produced duplicate pickup and destination pins.
                  if (_displayVehiclePosition == null &&
                      widget.vehicleProgress != null)
                    _routeVehicleMarker(
                      route,
                      icons.vehicle,
                      widget.vehicleProgress!,
                    ),
                  if (widget.showCars &&
                      _displayVehiclePosition == null &&
                      widget.nearbyDrivers.isNotEmpty)
                    ..._realNearbyVehicleMarkers(
                      widget.nearbyDrivers,
                      icons.vehicle,
                    ),
                },
              },
              onMapTap: widget.onMapTap,
              onCameraMove: _handleCameraMove,
              onCameraIdle: _handleCameraIdle,
              scrollGesturesEnabled: widget.scrollGesturesEnabled,
              zoomGesturesEnabled: widget.zoomGesturesEnabled,
              rotateGesturesEnabled: widget.rotateGesturesEnabled,
              polylines: {
                if (route != null) ...citirideRoutePolylines(route.points),
              },
            );
          },
        ),
        if (showPickupOverlay && _pickupScreen != null)
          _RoutePointOverlay(
            point: _pickupScreen!,
            label: pickupLabel,
            showPulse: widget.showPickupPulse,
            showStem: true,
            isDestination: false,
          ),
        if (widget.showDestinationMarker &&
            useMapOverlays &&
            route != null &&
            destinationLabel.trim().isNotEmpty &&
            _destinationScreen != null)
          _RoutePointOverlay(
            point: _destinationScreen!,
            label: destinationLabel,
            // The destination stays visible as a live location beacon while
            // the rider is following the trip.
            showPulse: true,
            showStem: true,
            isDestination: true,
          ),
        Positioned(
          left: 0,
          top: 0,
          width: 1,
          height: 1,
          child: Opacity(
            opacity: 0,
            alwaysIncludeSemantics: true,
            child: Text(
              widget.routeSemanticsLabel,
              semanticsLabel: widget.routeSemanticsLabel,
            ),
          ),
        ),
      ],
    );
  }
}

class _RoutePointOverlay extends StatelessWidget {
  const _RoutePointOverlay({
    required this.point,
    required this.label,
    required this.showPulse,
    required this.showStem,
    required this.isDestination,
  });

  final Offset point;
  final String label;
  final bool showPulse;
  final bool showStem;
  final bool isDestination;

  @override
  Widget build(BuildContext context) {
    final cleanLabel = label.trim();
    const pulseSize = 72.0;
    const labelHeight = 23.0;
    final labelWidth = cleanLabel.isEmpty
        ? 0.0
        : math.min(168.0, math.max(64.0, cleanLabel.length * 7.1 + 24));

    return IgnorePointer(
      child: Stack(
        children: [
          if (showPulse && isDestination)
            Positioned(
              left: point.dx - pulseSize / 2,
              top: point.dy - 61,
              child: const _RouteDestinationPulse(),
            ),
          if (showPulse && !isDestination)
            Positioned(
              left: point.dx - pulseSize / 2,
              top: point.dy - pulseSize / 2,
              child: const CitirideLocationStatusPulse(
                size: pulseSize,
                iconSize: 44,
              ),
            ),
          if (showStem && cleanLabel.isNotEmpty)
            Positioned(
              left: point.dx - 1,
              top: point.dy - 34,
              child: Container(
                width: 2,
                height: 18,
                decoration: BoxDecoration(
                  color: const Color(0xFF2E2A2A),
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ),
          // Anchor dot on the route endpoint (under the label stem).
          if (!showPulse)
            Positioned(
              left: point.dx - 6,
              top: point.dy - 6,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: AppColors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.citirideYellow, width: 3),
                ),
              ),
            ),
          if (cleanLabel.isNotEmpty)
            Positioned(
              left: point.dx - labelWidth / 2,
              top: point.dy - 56,
              width: labelWidth,
              height: labelHeight,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.citirideYellow,
                  borderRadius: BorderRadius.circular(11.5),
                ),
                child: Center(
                  child: Text(
                    cleanLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: AppColors.citirideBlack,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      height: 1,
                      letterSpacing: 0,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A destination beacon matching the driver's embedded navigation marker.
/// Unlike the generic pickup dot, its pin tip is the actual route endpoint.
class _RouteDestinationPulse extends StatefulWidget {
  const _RouteDestinationPulse();

  @override
  State<_RouteDestinationPulse> createState() => _RouteDestinationPulseState();
}

class _RouteDestinationPulseState extends State<_RouteDestinationPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 72,
      height: 64,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final progress = Curves.easeOutCubic.transform(_controller.value);
          return Stack(
            alignment: Alignment.topCenter,
            clipBehavior: Clip.none,
            children: [
              Positioned(
                top: 0,
                child: Opacity(
                  opacity: (1 - progress) * 0.38,
                  child: Transform.scale(
                    scale: 0.58 + (progress * 0.72),
                    child: Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: AppColors.citirideYellow,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 4,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: AppColors.citirideBlack,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.white, width: 3),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x33000000),
                            blurRadius: 7,
                            offset: Offset(0, 3),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.location_on,
                        color: AppColors.white,
                        size: 25,
                      ),
                    ),
                    CustomPaint(
                      size: const Size(16, 13),
                      painter: const _DestinationMarkerTailPainter(),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DestinationMarkerTailPainter extends CustomPainter {
  const _DestinationMarkerTailPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = AppColors.citirideBlack);
  }

  @override
  bool shouldRepaint(covariant _DestinationMarkerTailPainter oldDelegate) =>
      false;
}

class _FallbackRouteMap extends StatelessWidget {
  const _FallbackRouteMap({
    required this.route,
    required this.showPickupPulse,
    required this.showDestinationMarker,
    required this.routeSemanticsLabel,
    required this.pickupLabel,
    required this.destinationLabel,
  });

  final CitirideRoute? route;
  final bool showPickupPulse;
  final bool showDestinationMarker;
  final String routeSemanticsLabel;
  final String pickupLabel;
  final String destinationLabel;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF050505),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = math.max(
            constraints.maxWidth / CitirideLiveRouteMap.designSize.width,
            constraints.maxHeight / CitirideLiveRouteMap.designSize.height,
          );
          final artWidth = CitirideLiveRouteMap.designSize.width * scale;
          final artHeight = CitirideLiveRouteMap.designSize.height * scale;
          final artLeft = (constraints.maxWidth - artWidth) / 2;
          final artTop = (constraints.maxHeight - artHeight) / 2;

          // Design-space pickup point from map direction SVG (approx. 113, 470
          // inside the 390x844 artboard after the route strip offsets).
          final pickupDesign = Offset(
            artLeft + (78 + 35) * scale,
            artTop + (135 + 165) * scale,
          );
          final destinationDesign = Offset(
            artLeft + (78 + 176) * scale,
            artTop + (135 + 43) * scale,
          );
          const pulseSize = 72.0;

          return ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  child: Semantics(
                    label: routeSemanticsLabel,
                    child: const SizedBox.expand(),
                  ),
                ),
                Positioned(
                  left: artLeft,
                  top: artTop,
                  width: artWidth,
                  height: artHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const CompatibleSvgPicture.asset(
                        'assets/images/Basemap image.svg',
                        fit: BoxFit.fill,
                        semanticsLabel: 'Route basemap',
                      ),
                      if (route != null)
                        Semantics(
                          label: routeSemanticsLabel,
                          child: CustomPaint(
                            painter: _FallbackRoutePainter(
                              route: route!,
                              pickupLabel: pickupLabel,
                              destinationLabel: destinationLabel,
                              drawPickupPin: !showPickupPulse,
                              drawDestinationPin: false,
                            ),
                            size: Size.infinite,
                          ),
                        ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.04),
                        ),
                      ),
                    ],
                  ),
                ),
                if (route != null && showPickupPulse)
                  Positioned(
                    left: pickupDesign.dx - pulseSize / 2,
                    top: pickupDesign.dy - pulseSize / 2,
                    child: const CitirideLocationStatusPulse(
                      size: pulseSize,
                      iconSize: 44,
                    ),
                  ),
                if (route != null && showDestinationMarker)
                  Positioned(
                    left: destinationDesign.dx - pulseSize / 2,
                    top: destinationDesign.dy - 61,
                    child: const _RouteDestinationPulse(),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

Marker _routeVehicleMarker(
  CitirideRoute route,
  BitmapDescriptor icon,
  double progress,
) {
  final vehicle = _pointAlongPolyline(
    route.points,
    progress.clamp(0.0, 1.0).toDouble(),
  );

  return Marker(
    markerId: const MarkerId('citiride-route-vehicle'),
    position: vehicle.position,
    icon: icon,
    anchor: const Offset(0.5, 0.5),
    flat: true,
    rotation: _vehicleRotation(vehicle.heading),
    zIndexInt: 5,
  );
}

Set<Marker> _realNearbyVehicleMarkers(
  List<NearbyDriver> drivers,
  BitmapDescriptor icon,
) {
  return {
    for (var i = 0; i < drivers.length; i += 1)
      Marker(
        markerId: MarkerId('citiride-nearby-driver-${drivers[i].driverId}'),
        position: LatLng(drivers[i].lat, drivers[i].lng),
        icon: icon,
        anchor: const Offset(0.5, 0.5),
        flat: true,
        rotation: _vehicleRotation(drivers[i].heading),
        zIndexInt: 2,
      ),
  };
}

double _vehicleRotation(double heading) {
  if (heading.isNaN || heading < 0) {
    return 0;
  }
  // The original car artwork sits 26° clockwise from north.
  return (heading - 26 + 360) % 360;
}

_RoutePolylinePoint _pointAlongPolyline(List<LatLng> points, double progress) {
  if (points.length < 2) {
    final point = points.isEmpty ? const LatLng(6.3350, 5.6037) : points.first;
    return _RoutePolylinePoint(position: point, heading: 0);
  }

  final segments = <_PolylineSegment>[];
  var totalDistance = 0.0;
  for (var i = 0; i < points.length - 1; i += 1) {
    final start = points[i];
    final end = points[i + 1];
    final distance = _distanceMeters(start, end);
    if (distance <= 0) {
      continue;
    }
    totalDistance += distance;
    segments.add(
      _PolylineSegment(start: start, end: end, distanceMeters: distance),
    );
  }

  if (segments.isEmpty || totalDistance <= 0) {
    return _RoutePolylinePoint(position: points.first, heading: 0);
  }

  var targetDistance = totalDistance * progress;
  for (final segment in segments) {
    if (targetDistance > segment.distanceMeters) {
      targetDistance -= segment.distanceMeters;
      continue;
    }

    final ratio = targetDistance / segment.distanceMeters;
    final position = LatLng(
      segment.start.latitude +
          (segment.end.latitude - segment.start.latitude) * ratio,
      segment.start.longitude +
          (segment.end.longitude - segment.start.longitude) * ratio,
    );

    return _RoutePolylinePoint(
      position: position,
      heading: _bearingDegrees(segment.start, segment.end),
    );
  }

  final lastSegment = segments.last;
  return _RoutePolylinePoint(
    position: lastSegment.end,
    heading: _bearingDegrees(lastSegment.start, lastSegment.end),
  );
}

double _distanceMeters(LatLng first, LatLng second) {
  const earthRadiusMeters = 6371000.0;
  final lat1 = _radians(first.latitude);
  final lat2 = _radians(second.latitude);
  final deltaLat = _radians(second.latitude - first.latitude);
  final deltaLng = _radians(second.longitude - first.longitude);
  final a =
      math.sin(deltaLat / 2) * math.sin(deltaLat / 2) +
      math.cos(lat1) *
          math.cos(lat2) *
          math.sin(deltaLng / 2) *
          math.sin(deltaLng / 2);
  final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  return earthRadiusMeters * c;
}

double _bearingDegrees(LatLng start, LatLng end) {
  final startLat = _radians(start.latitude);
  final endLat = _radians(end.latitude);
  final deltaLng = _radians(end.longitude - start.longitude);
  final y = math.sin(deltaLng) * math.cos(endLat);
  final x =
      math.cos(startLat) * math.sin(endLat) -
      math.sin(startLat) * math.cos(endLat) * math.cos(deltaLng);
  return ((_degrees(math.atan2(y, x)) + 360) % 360);
}

double _radians(double degrees) => degrees * math.pi / 180;

double _degrees(double radians) => radians * 180 / math.pi;

class _PolylineSegment {
  const _PolylineSegment({
    required this.start,
    required this.end,
    required this.distanceMeters,
  });

  final LatLng start;
  final LatLng end;
  final double distanceMeters;
}

class _RoutePolylinePoint {
  const _RoutePolylinePoint({required this.position, required this.heading});

  final LatLng position;
  final double heading;
}

class _FallbackRoutePainter extends CustomPainter {
  const _FallbackRoutePainter({
    required this.route,
    required this.pickupLabel,
    required this.destinationLabel,
    required this.drawPickupPin,
    required this.drawDestinationPin,
  });

  final CitirideRoute route;
  final String pickupLabel;
  final String destinationLabel;
  final bool drawPickupPin;
  final bool drawDestinationPin;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width / 390, size.height / 844);
    final left = (size.width - (390 * scale)) / 2 + 78 * scale;
    final top = (size.height - (844 * scale)) / 2 + 135 * scale;
    Offset mapPoint(double x, double y) =>
        Offset(left + x * scale, top + y * scale);

    final start = mapPoint(35, 165);
    final end = mapPoint(176, 43);

    final path = Path()
      ..moveTo(mapPoint(39, 154).dx, mapPoint(39, 154).dy)
      ..cubicTo(
        mapPoint(40.28, 149.39).dx,
        mapPoint(40.28, 149.39).dy,
        mapPoint(45.51, 147.17).dx,
        mapPoint(45.51, 147.17).dy,
        mapPoint(49.72, 149.44).dx,
        mapPoint(49.72, 149.44).dy,
      )
      ..lineTo(mapPoint(91.27, 171.87).dx, mapPoint(91.27, 171.87).dy)
      ..cubicTo(
        mapPoint(95.03, 173.90).dx,
        mapPoint(95.03, 173.90).dy,
        mapPoint(99.73, 172.61).dx,
        mapPoint(99.73, 172.61).dy,
        mapPoint(101.93, 168.93).dx,
        mapPoint(101.93, 168.93).dy,
      )
      ..lineTo(mapPoint(177, 43.5).dx, mapPoint(177, 43.5).dy);

    final line = Paint()
      ..color = AppColors.citirideYellow
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    canvas.drawPath(path, line);

    _drawLabeledPin(
      canvas,
      start,
      pickupLabel,
      withHalo: drawPickupPin,
      drawPin: drawPickupPin,
    );
    _drawLabeledPin(
      canvas,
      end,
      destinationLabel,
      withHalo: false,
      drawPin: drawDestinationPin,
    );
  }

  void _drawLabeledPin(
    Canvas canvas,
    Offset point,
    String label, {
    required bool withHalo,
    required bool drawPin,
  }) {
    if (drawPin) {
      if (withHalo) {
        canvas.drawCircle(
          point,
          32,
          Paint()..color = AppColors.citirideYellow.withValues(alpha: 0.2),
        );
      }

      canvas.drawCircle(point, 12, Paint()..color = AppColors.white);
      canvas.drawCircle(
        point,
        7,
        Paint()
          ..color = AppColors.citirideYellow
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4,
      );
    }

    final clean = label.trim();
    if (clean.isEmpty) {
      return;
    }

    final paragraph = _paragraph(clean);
    paragraph.layout(const ui.ParagraphConstraints(width: 160));
    final width = math.min(
      160.0,
      math.max(64.0, paragraph.maxIntrinsicWidth + 24),
    );
    final pillTop = point.dy - 42;
    final pill = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(point.dx, pillTop),
        width: width,
        height: 23,
      ),
      const Radius.circular(11.5),
    );
    canvas.drawRRect(pill, Paint()..color = AppColors.citirideYellow);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(point.dx, (pillTop + 11.5 + point.dy - 12) / 2),
          width: 2,
          height: math.max(8, point.dy - 12 - (pillTop + 11.5)),
        ),
        const Radius.circular(1),
      ),
      Paint()..color = const Color(0xFF2E2A2A),
    );
    canvas.drawParagraph(
      paragraph,
      Offset(point.dx - paragraph.maxIntrinsicWidth / 2, pillTop - 5.5),
    );
  }

  ui.Paragraph _paragraph(String text) {
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textAlign: TextAlign.center,
              maxLines: 1,
              ellipsis: '...',
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: AppColors.citirideBlack,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          )
          ..addText(text);
    return builder.build();
  }

  @override
  bool shouldRepaint(covariant _FallbackRoutePainter oldDelegate) {
    return oldDelegate.route != route ||
        oldDelegate.pickupLabel != pickupLabel ||
        oldDelegate.destinationLabel != destinationLabel ||
        oldDelegate.drawPickupPin != drawPickupPin ||
        oldDelegate.drawDestinationPin != drawDestinationPin;
  }
}

class _RouteMarkerIcons {
  const _RouteMarkerIcons({
    required this.pickupPin,
    required this.destinationPin,
    required this.vehicle,
  });

  final BitmapDescriptor pickupPin;
  final BitmapDescriptor destinationPin;
  final BitmapDescriptor vehicle;

  static Future<_RouteMarkerIcons> create({
    required String vehicleAssetName,
    required double vehicleWidth,
    required double vehicleHeight,
  }) async {
    final pickupPin = await _dotPin(hasHalo: true);
    final destinationPin = await _dotPin(hasHalo: false);
    final vehicle = await _vehicleIcon(
      vehicleAssetName,
      vehicleWidth,
      vehicleHeight,
    );
    return _RouteMarkerIcons(
      pickupPin: pickupPin,
      destinationPin: destinationPin,
      vehicle: vehicle,
    );
  }

  static Future<BitmapDescriptor> _dotPin({required bool hasHalo}) async {
    const dpr = 3.0;
    const size = 48.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(dpr);
    final center = const Offset(size / 2, size / 2);

    if (hasHalo) {
      canvas.drawCircle(
        center,
        22,
        Paint()..color = AppColors.citirideYellow.withValues(alpha: 0.2),
      );
    }
    canvas.drawCircle(center, 11, Paint()..color = AppColors.white);
    canvas.drawCircle(
      center,
      7,
      Paint()
        ..color = AppColors.citirideYellow
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );

    final image = await recorder.endRecording().toImage(
      (size * dpr).round(),
      (size * dpr).round(),
    );
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    final bytes = byteData?.buffer.asUint8List() ?? Uint8List(0);
    if (bytes.isEmpty) {
      return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueYellow);
    }

    return BitmapDescriptor.bytes(bytes, width: size, height: size);
  }

  static Future<BitmapDescriptor> _vehicleIcon(
    String assetName,
    double width,
    double height,
  ) async {
    try {
      if (assetName.toLowerCase().endsWith('.png')) {
        final data = await rootBundle.load(assetName);
        final codec = await ui.instantiateImageCodec(
          data.buffer.asUint8List(),
          targetWidth: (width * 3).round(),
          targetHeight: (height * 3).round(),
        );
        final frame = await codec.getNextFrame();
        final car = frame.image;
        final squareLogical = math.max(width, height);
        final squarePx = (squareLogical * 3).round();
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.translate(squarePx / 2, squarePx / 2);
        canvas.rotate(-math.pi / 2);
        canvas.drawImageRect(
          car,
          Rect.fromLTWH(
            0,
            0,
            car.width.toDouble(),
            car.height.toDouble(),
          ),
          Rect.fromCenter(
            center: Offset.zero,
            width: width * 3,
            height: height * 3,
          ),
          Paint()..filterQuality = FilterQuality.high,
        );
        car.dispose();
        codec.dispose();
        final image = await recorder.endRecording().toImage(squarePx, squarePx);
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        final bytes = byteData?.buffer.asUint8List() ?? Uint8List(0);
        if (bytes.isEmpty) {
          return BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueYellow,
          );
        }
        return BitmapDescriptor.bytes(
          bytes,
          width: squareLogical,
          height: squareLogical,
        );
      }

      final rawSvg = await rootBundle.loadString(assetName);
      final normalizedSvg = CompatibleSvgPicture.normalizeSvgForRuntime(rawSvg);
      final pictureInfo = await vg.loadPicture(
        SvgStringLoader(normalizedSvg),
        null,
      );
      final car = await pictureInfo.picture.toImage(
        (width * 3).round(),
        (height * 3).round(),
      );
      pictureInfo.picture.dispose();

      final squareLogical = math.max(width, height);
      final squarePx = (squareLogical * 3).round();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.translate(squarePx / 2, squarePx / 2);
      canvas.drawImageRect(
        car,
        Rect.fromLTWH(
          0,
          0,
          car.width.toDouble(),
          car.height.toDouble(),
        ),
        Rect.fromCenter(
          center: Offset.zero,
          width: width * 3,
          height: height * 3,
        ),
        Paint()..filterQuality = FilterQuality.high,
      );
      final image = await recorder.endRecording().toImage(squarePx, squarePx);
      car.dispose();
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = byteData?.buffer.asUint8List() ?? Uint8List(0);
      if (bytes.isEmpty) {
        return BitmapDescriptor.defaultMarkerWithHue(
          BitmapDescriptor.hueYellow,
        );
      }

      return BitmapDescriptor.bytes(
        bytes,
        width: squareLogical,
        height: squareLogical,
      );
    } on Object {
      return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueYellow);
    }
  }
}
