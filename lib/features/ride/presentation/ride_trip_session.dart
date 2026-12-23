import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../data/ride_repository.dart';
import '../domain/live_ride.dart';
import '../../../core/notifications/rider_push_notifications.dart';

/// Snapshot of the active trip for map + screen routing.
class RideTripSnapshot {
  const RideTripSnapshot({
    required this.ride,
    this.driverLocation,
    this.driverProfile,
  });

  final LiveRide ride;
  final DriverLocation? driverLocation;
  final DriverProfileSummary? driverProfile;

  LatLng? get driverLatLng {
    final live = driverLocation;
    if (live != null && live.hasValidCoordinates) {
      return LatLng(live.lat, live.lng);
    }
    return null;
  }

  double? get driverHeading {
    return driverLocation?.heading;
  }

  DateTime? get driverUpdatedAt => driverLocation?.updatedAt?.toDate();

  /// Prefer the live `drivers/{id}` profile for the current [ride.driverId]
  /// so a previous driver's name never sticks after reassignment.
  String get driverName {
    final fromProfile = driverProfile?.displayName?.trim();
    if (fromProfile != null && fromProfile.isNotEmpty) {
      return fromProfile;
    }
    final fromRide = ride.driverName?.trim();
    if (fromRide != null && fromRide.isNotEmpty) {
      return fromRide;
    }
    return 'Driver';
  }

  String? get driverImage {
    final candidates = [driverProfile?.photoUri, ride.driverImage];
    for (final value in candidates) {
      final clean = value?.trim();
      if (clean != null &&
          (clean.startsWith('http://') || clean.startsWith('https://'))) {
        return clean;
      }
    }
    return null;
  }

  String? get driverVehicle {
    final fromProfile = driverProfile?.vehicleLabel?.trim();
    if (fromProfile != null && fromProfile.isNotEmpty) {
      return fromProfile;
    }
    return ride.driverVehicle;
  }

  String? get driverPlate {
    final fromProfile = driverProfile?.plateNumber?.trim();
    if (fromProfile != null && fromProfile.isNotEmpty) {
      return fromProfile;
    }
    return ride.driverPlate;
  }
}

/// Watches the ride document and its assigned driver's profile/location.
///
/// The trip-scoped location on `rides/{rideId}` is the primary feed. The
/// driver's heartbeat is retained as a short-lived fallback because older
/// driver builds and an interrupted ride-document write must never leave the
/// rider looking at a stationary car.
class RideTripSession {
  RideTripSession({
    required this.rideId,
    RideRepository? repository,
  }) : _repository = repository ?? RideRepository();

  final String rideId;
  final RideRepository _repository;

  StreamSubscription<LiveRide>? _rideSub;
  StreamSubscription<DriverProfileSummary>? _profileSub;
  StreamSubscription<DriverLocation>? _locationSub;
  String? _watchingDriverId;
  RideTripSnapshot? _latest;
  final _controller = StreamController<RideTripSnapshot>.broadcast();

  Stream<RideTripSnapshot> get snapshots => _controller.stream;
  RideTripSnapshot? get latest => _latest;

  void start() {
    _rideSub?.cancel();
    _rideSub = _repository.watchRide(rideId).listen(
      (ride) {
        final previousStatus = _latest?.ride.status;
        final sameDriver =
            ride.driverId != null &&
            ride.driverId!.trim().isNotEmpty &&
            ride.driverId == _watchingDriverId;
        final previousLocation = sameDriver ? _latest?.driverLocation : null;
        final tripLocation = _bestDriverLocation(
          tripLocation: ride.driverLocation,
          fallbackLocation: previousLocation,
        );
        _latest = RideTripSnapshot(
          ride: ride,
          driverLocation: tripLocation,
          driverProfile: sameDriver ? _latest?.driverProfile : null,
        );
        _controller.add(_latest!);
        if ((previousStatus == null || previousStatus == RideStatus.requested) &&
            (ride.status == RideStatus.accepted ||
                ride.status == RideStatus.arriving)) {
          RiderPushNotifications.instance.announceRideAccepted(ride.id);
        }
        _syncDriverWatches(ride.driverId);
      },
      onError: _controller.addError,
    );
  }

  void _syncDriverWatches(String? driverId) {
    final clean = driverId?.trim();
    if (clean == null || clean.isEmpty) {
      unawaited(_profileSub?.cancel() ?? Future<void>.value());
      unawaited(_locationSub?.cancel() ?? Future<void>.value());
      _profileSub = null;
      _locationSub = null;
      _watchingDriverId = null;
      return;
    }
    if (clean == _watchingDriverId) {
      return;
    }
    _watchingDriverId = clean;
    unawaited(_profileSub?.cancel() ?? Future<void>.value());
    unawaited(_locationSub?.cancel() ?? Future<void>.value());

    _profileSub = _repository.watchDriverProfile(clean).listen(
      (profile) {
        final ride = _latest?.ride;
        if (ride == null || ride.driverId != clean) {
          return;
        }
        _latest = RideTripSnapshot(
          ride: ride,
          driverLocation: _latest?.driverLocation,
          driverProfile: profile,
        );
        _controller.add(_latest!);
      },
      onError: (_) {
        // Profile is optional; fall back to ride-doc fields.
      },
    );

    _locationSub = _repository.watchDriverLocation(clean).listen(
      (location) {
        final ride = _latest?.ride;
        if (ride == null || ride.driverId != clean || !location.hasValidCoordinates) {
          return;
        }

        final preferredLocation = _bestDriverLocation(
          tripLocation: ride.driverLocation,
          fallbackLocation: location,
        );
        if (_sameLocation(_latest?.driverLocation, preferredLocation)) {
          return;
        }
        _latest = RideTripSnapshot(
          ride: ride,
          driverLocation: preferredLocation,
          driverProfile: _latest?.driverProfile,
        );
        _controller.add(_latest!);
      },
      onError: (_) {
        // The trip-scoped feed remains available if this fallback is denied
        // or a legacy driver does not publish a heartbeat.
      },
    );
  }

  DriverLocation? _bestDriverLocation({
    DriverLocation? tripLocation,
    DriverLocation? fallbackLocation,
  }) {
    if (tripLocation?.hasValidCoordinates == true &&
        !_isStaleLocation(tripLocation!)) {
      return tripLocation;
    }
    if (fallbackLocation?.hasValidCoordinates == true) {
      return fallbackLocation;
    }
    return tripLocation?.hasValidCoordinates == true ? tripLocation : null;
  }

  bool _isStaleLocation(DriverLocation location) {
    final updatedAt = location.updatedAt?.toDate();
    if (updatedAt == null) {
      return false;
    }
    return DateTime.now().difference(updatedAt) > const Duration(seconds: 10);
  }

  bool _sameLocation(DriverLocation? first, DriverLocation? second) {
    if (first == null || second == null) return first == second;
    return first.lat == second.lat &&
        first.lng == second.lng &&
        first.heading == second.heading &&
        first.updatedAt == second.updatedAt &&
        first.sequence == second.sequence;
  }

  Future<void> cancelRide() => _repository.cancelRide(rideId);

  Future<void> dispose() async {
    await _rideSub?.cancel();
    await _profileSub?.cancel();
    await _locationSub?.cancel();
    await _controller.close();
  }
}

/// Maps Firestore [RideStatus] → rider app route path.
String? routePathForRideStatus(
  RideStatus status, {
  bool paymentPaid = false,
}) {
  return switch (status) {
    RideStatus.requested => '/looking-for-driver',
    RideStatus.accepted => '/driver-found',
    RideStatus.arriving => '/arriving',
    RideStatus.waiting => '/ride-arrival',
    RideStatus.inProgress => '/driving-to-destination',
    RideStatus.confirmFare => paymentPaid ? '/ride-success' : '/ride-payment',
    RideStatus.completed => '/ride-success',
    RideStatus.cancelled => '/select-ride',
  };
}

/// Builds a complete deep-link for an unfinished ride. It is used when a
/// rider returns to the app, so navigation is restored from Firestore instead
/// of relying on the route that happened to be open before the app closed.
String? routeLocationForActiveRide(LiveRide ride) {
  if (ride.status.isTerminal) {
    return null;
  }

  final path = routePathForRideStatus(
    ride.status,
    paymentPaid: ride.isPaid,
  );
  if (path == null) {
    return null;
  }

  final fare = ride.fare.finalFare ?? ride.fare.estimated;
  final params = <String, String>{
    'rideId': ride.id,
    'ride': ride.rideType,
    'payment': ride.paymentMethod,
    'pickup': ride.pickup.address,
    'destination': ride.destination.address,
    'pickupLat': ride.pickup.lat.toStringAsFixed(7),
    'pickupLng': ride.pickup.lng.toStringAsFixed(7),
    'destinationLat': ride.destination.lat.toStringAsFixed(7),
    'destinationLng': ride.destination.lng.toStringAsFixed(7),
    'fare': fare.round().toString(),
  };
  final driverId = ride.driverId?.trim();
  if (driverId != null && driverId.isNotEmpty) {
    params['driverId'] = driverId;
  }

  return Uri(path: path, queryParameters: params).toString();
}

int rideStatusRank(RideStatus status) {
  return switch (status) {
    RideStatus.requested => 0,
    RideStatus.accepted => 1,
    RideStatus.arriving => 2,
    RideStatus.waiting => 3,
    RideStatus.inProgress => 4,
    RideStatus.confirmFare => 5,
    RideStatus.completed => 6,
    RideStatus.cancelled => -1,
  };
}

bool shouldNavigateForStatus({
  required RideStatus currentScreen,
  required RideStatus fromFirestore,
}) {
  if (fromFirestore == RideStatus.cancelled) {
    return true;
  }
  // Never bounce back to looking-for-driver; that remounts matching and
  // creates duplicate ride requests.
  if (fromFirestore == RideStatus.requested) {
    return false;
  }
  if (currentScreen == RideStatus.inProgress) {
    return fromFirestore == RideStatus.confirmFare ||
        fromFirestore == RideStatus.completed;
  }
  return rideStatusRank(fromFirestore) > rideStatusRank(currentScreen);
}

/// Navigate when Firestore status moves past the screen this UI represents.
void navigateForRideSnapshot({
  required BuildContext context,
  required RideStatus screenStatus,
  required RideTripSnapshot snapshot,
  required Map<String, String> queryParameters,
}) {
  final ride = snapshot.ride;
  if (!shouldNavigateForStatus(
    currentScreen: screenStatus,
    fromFirestore: ride.status,
  )) {
    return;
  }

  final path = routePathForRideStatus(
    ride.status,
    paymentPaid: ride.isPaid,
  );
  if (path == null || !context.mounted) {
    return;
  }

  final params = Map<String, String>.from(queryParameters);
  params['rideId'] = ride.id;
  if (ride.driverId != null && ride.driverId!.trim().isNotEmpty) {
    params['driverId'] = ride.driverId!.trim();
  }

  context.go(Uri(path: path, queryParameters: params).toString());
}

Timestamp? readOptionalTimestamp(Object? value) {
  return timestampFrom(value);
}
