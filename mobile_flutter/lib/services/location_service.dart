import 'dart:async';
import 'package:geolocator/geolocator.dart';

enum LocationAccessState {
  checking,
  serviceDisabled,
  denied,
  deniedForever,
  granted,
}

class LocationStatusSnapshot {
  final LocationAccessState access;
  final Position? position;
  final String? error;

  const LocationStatusSnapshot({
    required this.access,
    this.position,
    this.error,
  });

  bool get hasFix => access == LocationAccessState.granted && position != null;
}

class LocationManager {
  StreamSubscription<Position>? _sub;

  Future<LocationAccessState> checkAccess() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return LocationAccessState.serviceDisabled;

    final perm = await Geolocator.checkPermission();
    return _mapPermission(perm);
  }

  Future<LocationAccessState> requestAccess() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return LocationAccessState.serviceDisabled;

    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    return _mapPermission(perm);
  }

  LocationAccessState _mapPermission(LocationPermission perm) {
    switch (perm) {
      case LocationPermission.always:
      case LocationPermission.whileInUse:
        return LocationAccessState.granted;
      case LocationPermission.deniedForever:
        return LocationAccessState.deniedForever;
      case LocationPermission.denied:
      case LocationPermission.unableToDetermine:
        return LocationAccessState.denied;
    }
  }

  Future<Position?> getCurrentFix() async {
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 6),
        ),
      );
    } catch (_) {
      try {
        return await Geolocator.getLastKnownPosition();
      } catch (_) {
        return null;
      }
    }
  }

  void startTracking(void Function(Position pos) onPosition) {
    _sub?.cancel();
    _sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
      ),
    ).listen(onPosition, onError: (_) {});
  }

  Future<void> openLocationSettings() => Geolocator.openLocationSettings();

  Future<void> openAppSettings() => Geolocator.openAppSettings();

  void dispose() {
    _sub?.cancel();
  }
}
