import 'dart:async';

import 'package:auto_cpr/widgets/device_location_map.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

void main() {
  testWidgets('Unit 1 shares the phone GPS pin and keeps the last known fix', (
    tester,
  ) async {
    final previousPlatform = GeolocatorPlatform.instance;
    final gps = _PhoneLocation();
    GeolocatorPlatform.instance = gps;
    addTearDown(() {
      GeolocatorPlatform.instance = previousPlatform;
      unawaited(gps.updates.close());
    });

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: DeviceLocationMap())),
    );
    await tester.pumpAndSettle();
    List<LatLng> points() => tester
        .widget<MarkerLayer>(find.byType(MarkerLayer))
        .markers
        .map((marker) => marker.point)
        .toList();

    expect(points(), [
      DeviceLocationMap.unitTwoLocation,
      const LatLng(-6.34, 106.81),
    ]);
    expect(find.text('OtoCPR Unit 1'), findsOneWidget);
    expect(find.text('Last known phone location'), findsOneWidget);

    gps.updates.add(_position(-6.33, 106.82, 2));
    await tester.pumpAndSettle();
    expect(points().last, const LatLng(-6.33, 106.82));
    expect(find.text('Last known phone location'), findsNothing);
    expect(find.text('This Device'), findsNWidgets(2));

    gps.updates.addError(const LocationServiceDisabledException());
    await tester.pumpAndSettle();
    expect(points().last, const LatLng(-6.33, 106.82));
    expect(find.text('Last known phone location'), findsOneWidget);

    gps.permission = LocationPermission.denied;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(points(), [DeviceLocationMap.unitTwoLocation]);
    expect(find.text('OtoCPR Unit 1'), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));
}

Position _position(double latitude, double longitude, int day) => Position(
  latitude: latitude,
  longitude: longitude,
  timestamp: DateTime.utc(2026, 12, day),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

class _PhoneLocation extends GeolocatorPlatform {
  final updates = StreamController<Position>();
  LocationPermission permission = LocationPermission.whileInUse;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<Position?> getLastKnownPosition({
    bool forceLocationManager = false,
  }) async => _position(-6.34, 106.81, 1);

  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) =>
      Completer<Position>().future;

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) =>
      updates.stream;
}
