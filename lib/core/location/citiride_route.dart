import 'dart:math' as math;

import 'package:google_maps_flutter/google_maps_flutter.dart';

class CitirideRoute {
  const CitirideRoute({
    required this.origin,
    required this.destination,
    required this.points,
    required this.distanceMeters,
    required this.duration,
    this.isEstimated = false,
  });

  final LatLng origin;
  final LatLng destination;
  final List<LatLng> points;
  final int distanceMeters;
  final Duration duration;
  final bool isEstimated;

  factory CitirideRoute.estimated({
    required LatLng origin,
    required LatLng destination,
  }) {
    final distanceMeters = _distanceInMeters(origin, destination).round();
    const averageUrbanSpeedKmh = 28.0;
    final seconds = math
        .max(60, (distanceMeters / 1000) / averageUrbanSpeedKmh * 3600)
        .round();

    return CitirideRoute(
      origin: origin,
      destination: destination,
      points: _estimatedPath(origin, destination),
      distanceMeters: distanceMeters,
      duration: Duration(seconds: seconds),
      isEstimated: true,
    );
  }

  /// Projects [position] onto the closest segment of this route.
  ///
  /// GPS fixes naturally wander a few metres either side of a road. Rendering
  /// those raw fixes makes a vehicle look like it is cutting across the route,
  /// especially at turns. This projection is deliberately bounded so an
  /// actually off-route driver is still shown at their real position while a
  /// fresh route is being requested.
  CitirideRouteProjection? project(
    LatLng position, {
    double maxDistanceMeters = 75,
  }) {
    if (points.length < 2) return null;

    const latitudeScale = 111320.0;
    final longitudeScale =
        latitudeScale * math.cos(_degreesToRadians(position.latitude));
    var closestDistanceSquared = double.infinity;
    CitirideRouteProjection? closest;
    var distanceFromStartMeters = 0.0;

    for (var i = 0; i < points.length - 1; i += 1) {
      final start = points[i];
      final end = points[i + 1];
      final startX = (start.longitude - position.longitude) * longitudeScale;
      final startY = (start.latitude - position.latitude) * latitudeScale;
      final deltaX = (end.longitude - start.longitude) * longitudeScale;
      final deltaY = (end.latitude - start.latitude) * latitudeScale;
      final segmentLengthSquared = deltaX * deltaX + deltaY * deltaY;
      if (segmentLengthSquared <= 0) continue;

      final projection =
          (-(startX * deltaX + startY * deltaY) / segmentLengthSquared).clamp(
            0.0,
            1.0,
          ).toDouble();
      final nearestX = startX + projection * deltaX;
      final nearestY = startY + projection * deltaY;
      final distanceSquared = nearestX * nearestX + nearestY * nearestY;
      if (distanceSquared < closestDistanceSquared) {
        closestDistanceSquared = distanceSquared;
        final segmentDistance = _distanceInMeters(start, end);
        closest = CitirideRouteProjection(
          position: LatLng(
            start.latitude + (end.latitude - start.latitude) * projection,
            start.longitude + (end.longitude - start.longitude) * projection,
          ),
          heading: _bearingDegrees(start, end),
          distanceFromStartMeters:
              distanceFromStartMeters + segmentDistance * projection,
          distanceToRouteMeters: math.sqrt(distanceSquared),
        );
      }
      distanceFromStartMeters += _distanceInMeters(start, end);
    }

    if (closestDistanceSquared > maxDistanceMeters * maxDistanceMeters) {
      return null;
    }
    return closest;
  }

  /// Returns the bearing of the route segment nearest to [position].
  ///
  /// A null result means the position is too far from the route to use its
  /// bearing reliably; callers can then fall back to the device heading.
  double? headingAt(LatLng position) => project(position)?.heading;

  /// Returns the exact route coordinate [distanceMeters] from the start.
  ///
  /// This lets marker animations pass through every route vertex instead of
  /// drawing a straight chord across a turn between two GPS samples.
  LatLng pointAtDistance(double distanceMeters) {
    if (points.isEmpty) return origin;
    if (points.length == 1) return points.first;

    var remaining = math.max(0.0, distanceMeters).toDouble();
    for (var i = 0; i < points.length - 1; i += 1) {
      final start = points[i];
      final end = points[i + 1];
      final segmentDistance = _distanceInMeters(start, end);
      if (segmentDistance <= 0) continue;
      if (remaining > segmentDistance) {
        remaining -= segmentDistance;
        continue;
      }

      final ratio =
          (remaining / segmentDistance).clamp(0.0, 1.0).toDouble();
      return LatLng(
        start.latitude + (end.latitude - start.latitude) * ratio,
        start.longitude + (end.longitude - start.longitude) * ratio,
      );
    }

    return points.last;
  }

  LatLng get center {
    final bounds = latLngBounds;
    return LatLng(
      (bounds.southwest.latitude + bounds.northeast.latitude) / 2,
      (bounds.southwest.longitude + bounds.northeast.longitude) / 2,
    );
  }

  /// Prefer snapped polyline ends so pins sit on the drawn route.
  LatLng get routeStart => points.isNotEmpty ? points.first : origin;
  LatLng get routeEnd => points.isNotEmpty ? points.last : destination;

  LatLngBounds get latLngBounds {
    final allPoints = points.isEmpty ? [origin, destination] : points;
    var minLat = allPoints.first.latitude;
    var maxLat = allPoints.first.latitude;
    var minLng = allPoints.first.longitude;
    var maxLng = allPoints.first.longitude;

    for (final point in allPoints.skip(1)) {
      minLat = math.min(minLat, point.latitude);
      maxLat = math.max(maxLat, point.latitude);
      minLng = math.min(minLng, point.longitude);
      maxLng = math.max(maxLng, point.longitude);
    }

    return LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );
  }

  String get distanceText {
    if (distanceMeters < 1000) {
      return '${distanceMeters}m';
    }

    final kilometers = distanceMeters / 1000;
    final precision = kilometers >= 10 ? 0 : 1;
    return '${kilometers.toStringAsFixed(precision)}km';
  }

  String get durationText {
    final minutes = math.max(1, (duration.inSeconds / 60).ceil());
    return minutes == 1 ? '1 min' : '$minutes mins';
  }

  String get pickupEtaText {
    final minutes = math.max(2, (duration.inMinutes * 0.38).round());
    return minutes == 1 ? '1 min' : '$minutes mins';
  }

  String get arrivalText {
    final arrival = DateTime.now().add(duration);
    final hour = arrival.hour % 12 == 0 ? 12 : arrival.hour % 12;
    final minute = arrival.minute.toString().padLeft(2, '0');
    final suffix = arrival.hour >= 12 ? 'pm' : 'am';
    return 'Arrive by $hour:$minute$suffix';
  }

  static List<LatLng> _estimatedPath(LatLng origin, LatLng destination) {
    final deltaLat = destination.latitude - origin.latitude;
    final deltaLng = destination.longitude - origin.longitude;
    final length = math.sqrt((deltaLat * deltaLat) + (deltaLng * deltaLng));
    if (length <= 0.000001) {
      return [origin, destination];
    }

    final distanceMeters = _distanceInMeters(origin, destination);
    // Gentle bend + denser samples keep the fallback line smooth instead of
    // looking like a few jagged segments on the map.
    final curve = math.min(0.0016, math.max(0.00025, distanceMeters / 3200000));
    final normalLat = -deltaLng / length;
    final normalLng = deltaLat / length;
    final samples = math.max(24, math.min(48, (distanceMeters / 180).round()));

    LatLng pointAt(double t) {
      final ease = t * t * (3 - (2 * t));
      final arc = math.sin(t * math.pi) * curve;
      return LatLng(
        origin.latitude + (deltaLat * ease) + (normalLat * arc),
        origin.longitude + (deltaLng * ease) + (normalLng * arc),
      );
    }

    return [
      origin,
      for (var i = 1; i < samples; i++) pointAt(i / samples),
      destination,
    ];
  }

  static double _distanceInMeters(LatLng first, LatLng second) {
    const earthRadiusMeters = 6371000.0;
    final lat1 = _degreesToRadians(first.latitude);
    final lat2 = _degreesToRadians(second.latitude);
    final deltaLat = _degreesToRadians(second.latitude - first.latitude);
    final deltaLng = _degreesToRadians(second.longitude - first.longitude);

    final a =
        math.sin(deltaLat / 2) * math.sin(deltaLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(deltaLng / 2) *
            math.sin(deltaLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusMeters * c;
  }

  static double _bearingDegrees(LatLng start, LatLng end) {
    final startLat = _degreesToRadians(start.latitude);
    final endLat = _degreesToRadians(end.latitude);
    final deltaLng = _degreesToRadians(end.longitude - start.longitude);
    final y = math.sin(deltaLng) * math.cos(endLat);
    final x =
        math.cos(startLat) * math.sin(endLat) -
        math.sin(startLat) * math.cos(endLat) * math.cos(deltaLng);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  static double _degreesToRadians(double degrees) => degrees * math.pi / 180;
}

/// A GPS position snapped to a [CitirideRoute].
class CitirideRouteProjection {
  const CitirideRouteProjection({
    required this.position,
    required this.heading,
    required this.distanceFromStartMeters,
    required this.distanceToRouteMeters,
  });

  final LatLng position;
  final double heading;
  final double distanceFromStartMeters;
  final double distanceToRouteMeters;
}
