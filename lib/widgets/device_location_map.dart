import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';

class DeviceLocationMap extends StatefulWidget {
  const DeviceLocationMap({super.key});

  static const unitTwoLocation = LatLng(-6.3619112, 106.8237251);

  @override
  State<DeviceLocationMap> createState() => _DeviceLocationMapState();
}

enum _LocationAction { request, appSettings, locationSettings }

enum _MapView { both, phone, manual }

class _DeviceLocationMapState extends State<DeviceLocationMap>
    with WidgetsBindingObserver {
  final _controller = MapController();
  StreamSubscription<Position>? _positions;
  Position? _phone;
  _LocationAction? _action;
  String? _message;
  bool _checking = false;
  bool _mapReady = false;
  _MapView _view = _MapView.both;
  int _trackingSession = 0;

  bool get _supportsPhoneGps =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  LatLng? get _phonePoint {
    final phone = _phone;
    return phone == null ? null : LatLng(phone.latitude, phone.longitude);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_supportsPhoneGps) unawaited(_checkPermission());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_supportsPhoneGps && state == AppLifecycleState.resumed) {
      unawaited(_checkPermission());
    }
  }

  Future<void> _checkPermission({bool request = false}) async {
    if (_checking) return;
    _checking = true;
    try {
      var permission = await Geolocator.checkPermission();
      if (request && permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        _showAction('Location permission is off.', _LocationAction.appSettings);
      } else if (permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always) {
        final serviceEnabled = await Geolocator.isLocationServiceEnabled();
        if (!mounted) return;
        if (!serviceEnabled) {
          _showAction(
            'Phone location is off.',
            _LocationAction.locationSettings,
            keepPhone: true,
          );
          if (_phone == null) {
            unawaited(_loadLastKnownPosition(_trackingSession));
          }
        } else if (_positions == null) {
          _startTracking();
        }
      } else {
        _showAction(
          'Allow location to see this phone.',
          _LocationAction.request,
        );
      }
    } catch (_) {
      _showAction('Could not access phone location.', _LocationAction.request);
    } finally {
      _checking = false;
    }
  }

  void _startTracking() {
    final session = ++_trackingSession;
    setState(() {
      _message = 'Finding phone location…';
      _action = null;
    });
    _positions =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen(
          (position) => _updatePosition(position, session),
          onError: (Object error) {
            if (session == _trackingSession) {
              _showAction(
                'Could not update phone location.',
                _LocationAction.request,
                keepPhone: true,
              );
            }
          },
        );
    if (_phone == null) unawaited(_loadLastKnownPosition(session));
    unawaited(_initialPosition(session));
  }

  Future<void> _loadLastKnownPosition(int session) async {
    try {
      final position = await Geolocator.getLastKnownPosition();
      if (position != null && _phone == null) {
        _updatePosition(position, session, current: false);
      }
    } catch (_) {
      // Some devices have no cached location or make it unavailable.
    }
  }

  Future<void> _initialPosition(int session) async {
    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      _updatePosition(position, session);
    } catch (_) {
      if (mounted && session == _trackingSession && _message != null) {
        setState(() => _message = 'Waiting for phone location…');
      }
    }
  }

  void _showAction(
    String message,
    _LocationAction action, {
    bool keepPhone = false,
  }) {
    if (!mounted) return;
    ++_trackingSession;
    unawaited(_positions?.cancel());
    _positions = null;
    setState(() {
      if (!keepPhone) _phone = null;
      _message = message;
      _action = action;
    });
  }

  void _updatePosition(Position position, int session, {bool current = true}) {
    if (!mounted || session != _trackingSession) return;
    final previous = _phone;
    if (previous != null && position.timestamp.isBefore(previous.timestamp)) {
      return;
    }
    setState(() {
      _phone = position;
      if (current) {
        _message = null;
        _action = null;
      }
    });
    if (!_mapReady) return;
    switch (_view) {
      case _MapView.both:
        _showBoth();
      case _MapView.phone:
        _controller.move(_phonePoint!, _controller.camera.zoom);
      case _MapView.manual:
        break;
    }
  }

  Future<void> _handleLocationAction() async {
    switch (_action) {
      case _LocationAction.request:
        await _checkPermission(request: true);
      case _LocationAction.appSettings:
        await Geolocator.openAppSettings();
      case _LocationAction.locationSettings:
        await Geolocator.openLocationSettings();
      case null:
        return;
    }
  }

  void _showBoth() {
    final point = _phonePoint;
    if (!_mapReady || point == null) return;
    _view = _MapView.both;
    if (point.latitude == DeviceLocationMap.unitTwoLocation.latitude &&
        point.longitude == DeviceLocationMap.unitTwoLocation.longitude) {
      _controller.move(point, 16);
      return;
    }
    _controller.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints([
          point,
          DeviceLocationMap.unitTwoLocation,
        ]),
        padding: const EdgeInsets.fromLTRB(80, 82, 80, 58),
        maxZoom: 16,
      ),
    );
  }

  void _focusPhone() {
    final point = _phonePoint;
    if (!_mapReady || point == null) return;
    _view = _MapView.phone;
    _controller.move(point, 16);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ++_trackingSession;
    unawaited(_positions?.cancel());
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final phone = _phonePoint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
            height: 280,
            child: FlutterMap(
              mapController: _controller,
              options: MapOptions(
                initialCenter: DeviceLocationMap.unitTwoLocation,
                initialZoom: 16,
                minZoom: 2,
                maxZoom: 19,
                onMapReady: () {
                  _mapReady = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && _view == _MapView.both) _showBoth();
                  });
                },
                onPositionChanged: (_, hasGesture) {
                  if (hasGesture) _view = _MapView.manual;
                },
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                ),
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.auto_cpr',
                  tileProvider: NetworkTileProvider(silenceExceptions: true),
                ),
                MarkerLayer(
                  markers: [
                    _marker(
                      DeviceLocationMap.unitTwoLocation,
                      'OtoCPR Unit 2',
                      AppColors.purple,
                    ),
                    if (phone != null)
                      _marker(
                        phone,
                        'OtoCPR Unit 1',
                        AppColors.cyan,
                        detail: _message == null
                            ? 'This Device'
                            : 'Last known phone location',
                      ),
                  ],
                ),
                SimpleAttributionWidget(
                  source: const Text('OpenStreetMap'),
                  onTap: () => launchUrl(
                    Uri.parse('https://www.openstreetmap.org/copyright'),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (phone != null)
          Wrap(
            children: [
              TextButton(
                onPressed: _focusPhone,
                child: const Text('This Device'),
              ),
              TextButton(
                onPressed: _showBoth,
                child: const Text('Show both devices'),
              ),
            ],
          ),
        if (_message != null) ...[
          const SizedBox(height: 8),
          Text(_message!, style: const TextStyle(color: AppColors.gray)),
        ],
        if (_action != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _handleLocationAction,
              child: Text(switch (_action) {
                _LocationAction.request => 'Use phone location',
                _LocationAction.appSettings => 'Open app settings',
                _ => 'Open location settings',
              }),
            ),
          ),
      ],
    );
  }

  Marker _marker(
    LatLng point,
    String label,
    Color color, {
    String? detail,
  }) => Marker(
    point: point,
    width: detail == null ? 124 : 160,
    height: detail == null ? 58 : 78,
    alignment: Alignment.topCenter,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.bottomCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFF161522),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: const TextStyle(fontSize: 11, color: Colors.white),
                  ),
                  if (detail != null)
                    Text(
                      detail,
                      style: const TextStyle(
                        fontSize: 10,
                        color: AppColors.gray,
                      ),
                    ),
                ],
              ),
            ),
          ),
          Icon(Icons.location_on, size: 28, color: color),
        ],
      ),
    ),
  );
}
