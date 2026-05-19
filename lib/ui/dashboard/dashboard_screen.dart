import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'dart:async';
import 'dart:math' as math;
import '../../location_service.dart';
import '../../core/rule_engine.dart';
import '../../core/ml_service.dart';
import '../face_camera.dart';
import '../alarm_overlay.dart';
import '../setup_screen.dart';
import '../../providers/drowsiness_provider.dart';
import '../../core/audio_service.dart';
import '../../core/tts_service.dart';
import '../../themes/app_theme.dart';
import '../../models/drowsiness_state.dart';
import '../widgets/glass_card.dart';
import 'widgets/eye_metrics_card.dart';
import 'widgets/telematics_card.dart';

class DashboardScreen extends StatefulWidget {
  final LatLng? startPoint;
  final LatLng? endPoint;

  const DashboardScreen({super.key, this.startPoint, this.endPoint});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final MapController _mapController = MapController();
  final LocationService _locationService = LocationService();
  final RuleEngine _ruleEngine = RuleEngine();
  final AudioService _audioService = AudioService();
  final TtsService _ttsService = TtsService();
  late final MLService _mlService;

  LatLng _currentPosition = const LatLng(33.6844, 73.0479);
  double _currentHeading = 0.0;
  int _currentSpeed = 0;
  bool _isPermissionGranted = false;
  List<LatLng> _routePoints = [];
  int _simulationIndex = 0;
  int _speedMultiplier = 1;
  Timer? _simulationTimer;

  String _distanceRemainingText = "-- km";
  String _timeRemainingText = "-- min";

  Color _statusColor = AppTheme.electricGreen;
  String _statusText = "SYSTEM ACTIVE: SAFE";
  bool _isDarkMode = true;
  bool _isSimulating = false;
  bool _isFollowMode = true;

  // --- TELEMETRY TRACKERS ---
  int _topSpeed = 0;
  double _totalDistanceKm = 0.0;
  int _speedingInfractions = 0;
  int _microSleeps = 0;
  bool _wasSpeeding = false;
  DrowsinessSeverity _lastSeverity = DrowsinessSeverity.safe;
  LatLng? _lastTrackedPosition;

  // FIXED: Added a session timer to filter out initial hardware jumps
  final DateTime _sessionStartTime = DateTime.now();

  @override
  void initState() {
    super.initState();
    _mlService = MLService();
    _mlService.initialize();

    if (widget.startPoint != null) {
      _currentPosition = widget.startPoint!;
      _lastTrackedPosition = _currentPosition;
    }

    _mlService.eyeDataStream.listen((eyeData) {
      if (eyeData.hasValidData) {
        context.read<DrowsinessProvider>().updateEyeOpenness(
          eyeData.leftEyeOpenProbability!,
          eyeData.rightEyeOpenProbability!,
        );
      }
    });

    _initializeTracking();
    if (widget.startPoint != null && widget.endPoint != null) {
      _fetchRoute(widget.startPoint!, widget.endPoint!);
    }
  }

  void _updateTelemetry() {
    if (_currentSpeed > _topSpeed) _topSpeed = _currentSpeed;

    if (_lastTrackedPosition != null) {
      const Distance distanceHelper = Distance();
      _totalDistanceKm += distanceHelper.as(LengthUnit.Meter, _lastTrackedPosition!, _currentPosition) / 1000.0;
    }
    _lastTrackedPosition = _currentPosition;

    bool isSpeedingNow = _currentSpeed > _ruleEngine.speedLimit && _ruleEngine.speedLimit > 0;
    if (isSpeedingNow && !_wasSpeeding) {
      _speedingInfractions++;
    }
    _wasSpeeding = isSpeedingNow;

    if (mounted) {
      final severity = context.read<DrowsinessProvider>().state.severity;
      if ((severity == DrowsinessSeverity.danger || severity == DrowsinessSeverity.emergency) &&
          _lastSeverity != DrowsinessSeverity.danger && _lastSeverity != DrowsinessSeverity.emergency) {
        _microSleeps++;
      }
      _lastSeverity = severity;
    }
  }

  Future<void> _fetchRoute(LatLng start, LatLng end) async {
    final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/${start.longitude},${start.latitude};${end.longitude},${end.latitude}?overview=full&geometries=polyline');

    try {
      final response = await http.get(url);
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data['routes'] != null && data['routes'].isNotEmpty) {
          final route = data['routes'][0];
          final geometry = route['geometry'];
          setState(() {
            _routePoints = _decodePolyline(geometry);
            _updateRouteLabels();
          });

          if (_routePoints.isNotEmpty) {
            final bounds = LatLngBounds.fromPoints(_routePoints);
            _mapController.fitCamera(CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(70)));
          }
        }
      }
    } catch (e) {
      debugPrint('Error fetching route: $e');
    }
  }

  void _updateRouteLabels() {
    if (_routePoints.isEmpty) return;
    setState(() {
      _distanceRemainingText = "${((_routePoints.length - _simulationIndex) * 0.1).toStringAsFixed(1)} km";
      _timeRemainingText = "${((_routePoints.length - _simulationIndex) / (2 * _speedMultiplier)).round()} min";
    });
  }

  List<LatLng> _decodePolyline(String str) {
    List<LatLng> polyline = [];
    int index = 0, len = str.length;
    int lat = 0, lng = 0;

    while (index < len) {
      int b, shift = 0, result = 0;
      do {
        b = str.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      int dlat = ((result & 1) != 0 ? ~(result >> 1) : (result >> 1));
      lat += dlat;

      shift = 0;
      result = 0;
      do {
        b = str.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      int dlng = ((result & 1) != 0 ? ~(result >> 1) : (result >> 1));
      lng += dlng;

      polyline.add(LatLng(lat / 1E5, lng / 1E5));
    }
    return polyline;
  }

  Future<void> _initializeTracking() async {
    bool granted = await _locationService.requestLocationPermission();
    setState(() {
      _isPermissionGranted = granted;
    });

    if (granted && !_isSimulating) {
      _locationService.getLiveLocationStream().listen((Position position) {
        if (mounted && !_isSimulating) {

          // FIXED: 1. GPS Warm-up Filter (Ignore jumps in the first 3 seconds)
          if (DateTime.now().difference(_sessionStartTime).inSeconds < 3) return;

          // FIXED: 2. Accuracy Filter (Ignore teleportation jumps indoors)
          if (position.accuracy > 25.0) return;

          setState(() {
            _currentHeading = position.heading;
            _currentPosition = LatLng(position.latitude, position.longitude);
            _currentSpeed = (position.speed * 3.6).round();

            _ruleEngine.updateAreaSpeedLimit(_currentPosition.latitude, _currentPosition.longitude);
            _updateTelemetry();

            if (_currentSpeed > _ruleEngine.speedLimit && _ruleEngine.speedLimit > 0) {
              _statusColor = AppTheme.dangerRed;
              _statusText = "SPEED LIMIT EXCEEDED";
            } else {
              _statusColor = AppTheme.electricGreen;
              _statusText = "SYSTEM ACTIVE: SAFE";
            }
          });

          if (_currentSpeed > _ruleEngine.speedLimit && _ruleEngine.speedLimit > 0) {
            _audioService.playWarningOnce();
            _ttsService.speakSpeedWarning(isTesting: false);
          }

          if (_isFollowMode) {
            _mapController.move(_currentPosition, _mapController.camera.zoom);
          }
        }
      });
    }
  }

  void _recenterToCurrentLocation() async {
    setState(() {
      _isFollowMode = true;
    });
    try {
      Position position = await Geolocator.getCurrentPosition();
      LatLng current = LatLng(position.latitude, position.longitude);
      _mapController.move(current, 16.0);
      setState(() {
        _currentPosition = current;
        _currentHeading = position.heading;
      });
    } catch (e) {
      debugPrint("Error recentering: $e");
    }
  }

  void _startSimulation() {
    if (_routePoints.isEmpty) return;
    _simulationTimer?.cancel();

    setState(() {
      _isSimulating = true;
      if (_simulationIndex >= _routePoints.length) {
        _simulationIndex = 0;
      }

      _currentSpeed = (40 * _speedMultiplier).round();
      _ruleEngine.updateAreaSpeedLimit(_currentPosition.latitude, _currentPosition.longitude);
      _updateTelemetry();

      if (_currentSpeed > _ruleEngine.speedLimit && _ruleEngine.speedLimit > 0) {
        _statusColor = AppTheme.dangerRed;
        _statusText = "SPEED LIMIT EXCEEDED";
      } else {
        _statusColor = AppTheme.electricGreen;
        _statusText = "SYSTEM ACTIVE: SAFE";
      }
    });

    if (_currentSpeed > _ruleEngine.speedLimit && _ruleEngine.speedLimit > 0) {
      _audioService.playWarningOnce();
      _ttsService.speakSpeedWarning(isTesting: true);
    }

    _runSimulationLoop();
  }

  void _runSimulationLoop() {
    _simulationTimer?.cancel();
    _simulationTimer = Timer.periodic(
      Duration(milliseconds: (800 / _speedMultiplier).round()),
          (timer) {
        if (_simulationIndex < _routePoints.length) {
          LatLng nextPos = _routePoints[_simulationIndex];
          double heading = 0;
          if (_simulationIndex > 0) {
            heading = _calculateBearing(_routePoints[_simulationIndex - 1], nextPos);
          }

          setState(() {
            _currentHeading = heading;
            _currentPosition = nextPos;
            _currentSpeed = (40 * _speedMultiplier).round();
            _simulationIndex++;
            _updateRouteLabels();

            _ruleEngine.updateAreaSpeedLimit(_currentPosition.latitude, _currentPosition.longitude);
            _updateTelemetry();

            if (_currentSpeed > _ruleEngine.speedLimit && _ruleEngine.speedLimit > 0) {
              _statusColor = AppTheme.dangerRed;
              _statusText = "SPEED LIMIT EXCEEDED";
            } else {
              _statusColor = AppTheme.electricGreen;
              _statusText = "SYSTEM ACTIVE: SAFE";
            }
          });

          if (_currentSpeed > _ruleEngine.speedLimit && _ruleEngine.speedLimit > 0) {
            _audioService.playWarningOnce();
            _ttsService.speakSpeedWarning(isTesting: true);
          }

          if (_isFollowMode) {
            _mapController.move(_currentPosition, _mapController.camera.zoom);
          }
        } else {
          _stopSimulation();
        }
      },
    );
  }

  double _calculateBearing(LatLng start, LatLng end) {
    double lat1 = start.latitude * math.pi / 180;
    double lon1 = start.longitude * math.pi / 180;
    double lat2 = end.latitude * math.pi / 180;
    double lon2 = end.longitude * math.pi / 180;

    double dLon = lon2 - lon1;
    double y = math.sin(dLon) * math.cos(lat2);
    double x = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    double brng = math.atan2(y, x);
    return (brng * 180 / math.pi + 360) % 360;
  }

  void _stopSimulation() {
    _simulationTimer?.cancel();
    setState(() {
      _isSimulating = false;
      _currentSpeed = 0;
      _statusColor = AppTheme.electricGreen;
      _statusText = "SYSTEM ACTIVE: SAFE";
    });
  }

  void _showTripSummary() {
    int penaltyPoints = _speedingInfractions + (_microSleeps * 2);
    String grade;
    Color gradeColor;

    if (penaltyPoints == 0) { grade = "A+"; gradeColor = AppTheme.neonCyan; }
    else if (penaltyPoints <= 2) { grade = "A"; gradeColor = AppTheme.electricGreen; }
    else if (penaltyPoints <= 4) { grade = "B"; gradeColor = AppTheme.warningAmber; }
    else if (penaltyPoints <= 6) { grade = "C"; gradeColor = Colors.orange; }
    else if (penaltyPoints <= 8) { grade = "D"; gradeColor = Colors.deepOrange; }
    else { grade = "F"; gradeColor = AppTheme.dangerRed; }

    showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        isDismissible: false,
        enableDrag: false,
        builder: (context) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: const BoxDecoration(
              color: AppTheme.background,
              borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
              boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 20, spreadRadius: 5)],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 50, height: 5, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(10))),
                const SizedBox(height: 20),
                const Text("TRIP TELEMETRY REPORT", style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold, letterSpacing: 1.5)),
                const SizedBox(height: 20),

                Container(
                  width: 100, height: 100,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: gradeColor, width: 4),
                    boxShadow: [BoxShadow(color: gradeColor.withOpacity(0.3), blurRadius: 15, spreadRadius: 2)],
                  ),
                  child: Center(
                    child: Text(grade, style: TextStyle(color: gradeColor, fontSize: 48, fontWeight: FontWeight.w900)),
                  ),
                ),
                const SizedBox(height: 10),
                Text("SAFETY GRADE", style: TextStyle(color: gradeColor, fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 2)),
                const SizedBox(height: 30),

                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _buildStatColumn(Icons.speed, "TOP SPEED", "$_topSpeed km/h", AppTheme.neonCyan),
                    _buildStatColumn(Icons.route, "DISTANCE", "${_totalDistanceKm.toStringAsFixed(1)} km", AppTheme.electricGreen),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _buildStatColumn(Icons.warning_amber_rounded, "SPEED VIOLATIONS", "$_speedingInfractions", _speedingInfractions > 0 ? AppTheme.warningAmber : AppTheme.electricGreen),
                    _buildStatColumn(Icons.remove_red_eye, "MICRO-SLEEPS", "$_microSleeps", _microSleeps > 0 ? AppTheme.dangerRed : AppTheme.electricGreen),
                  ],
                ),

                const SizedBox(height: 40),
                SizedBox(
                  width: double.infinity,
                  height: 55,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.dangerRed,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                    ),
                    onPressed: () {
                      _stopSimulation();
                      Navigator.pop(context);
                      Navigator.pushReplacement(context, MaterialPageRoute(builder: (context) => const SetupScreen()));
                    },
                    child: const Text("END TRIP & EXIT", style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ),
          );
        }
    );
  }

  Widget _buildStatColumn(IconData icon, String label, String value, Color color) {
    return Column(
      children: [
        Icon(icon, color: color, size: 28),
        const SizedBox(height: 8),
        Text(value, style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
        const SizedBox(height: 4),
        Text(label, style: TextStyle(color: Colors.white54, fontSize: 10, letterSpacing: 1.0, fontWeight: FontWeight.bold)),
      ],
    );
  }

  @override
  void dispose() {
    _mlService.dispose();
    _simulationTimer?.cancel();
    _audioService.dispose();
    _ttsService.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isPermissionGranted) {
      return const Scaffold(
        body: Center(child: Text("Please grant location permissions.")),
      );
    }

    return Consumer<DrowsinessProvider>(
      builder: (context, drowsinessProvider, child) {
        final severity = drowsinessProvider.state.severity;
        Color overlayStatusColor = _statusColor;
        IconData severityIcon = Icons.verified_user_rounded;

        if (drowsinessProvider.isDrowsy || drowsinessProvider.isSOSActive) {
          overlayStatusColor = AppTheme.dangerRed;
          severityIcon = Icons.dangerous;
        } else if (severity == DrowsinessSeverity.tired) {
          overlayStatusColor = AppTheme.warningAmber;
          severityIcon = Icons.warning_amber_rounded;
        } else if (_statusColor == AppTheme.dangerRed) {
          severityIcon = Icons.speed;
        }

        return Scaffold(
          body: Stack(
            children: [
              FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: _currentPosition,
                  initialZoom: 14.0,
                  interactionOptions: const InteractionOptions(flags: InteractiveFlag.all),
                  onPositionChanged: (pos, hasGesture) {
                    if (hasGesture && _isFollowMode) {
                      setState(() {
                        _isFollowMode = false;
                      });
                    }
                  },
                ),
                children: [
                  TileLayer(
                    urlTemplate: _isDarkMode
                        ? 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png'
                        : 'https://{s}.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}{r}.png',
                    subdomains: const ['a', 'b', 'c', 'd'],
                    userAgentPackageName: 'com.example.ai_driving_assistant',
                  ),
                  if (_routePoints.isNotEmpty)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: _routePoints.sublist(_simulationIndex),
                          color: AppTheme.neonCyan.withOpacity(0.8),
                          strokeWidth: 6,
                        ),
                      ],
                    ),
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: _currentPosition,
                        width: 55,
                        height: 55,
                        child: Transform.rotate(
                          angle: (_currentHeading) * math.pi / 180,
                          child: const Icon(
                            Icons.navigation,
                            color: AppTheme.neonCyan,
                            size: 45,
                            shadows: [Shadow(color: Colors.black45, blurRadius: 10)],
                          ),
                        ),
                      ),
                      if (widget.endPoint != null)
                        Marker(
                          point: widget.endPoint!,
                          width: 45,
                          height: 45,
                          child: const Icon(Icons.location_on, color: Colors.redAccent, size: 40),
                        ),
                    ],
                  ),
                ],
              ),

              Positioned(
                top: MediaQuery.of(context).padding.top + 10,
                left: 16,
                child: CircleAvatar(
                  backgroundColor: Colors.black54,
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () {
                      _simulationTimer?.cancel();

                      // FIXED: Increased the threshold to bypass scorecard.
                      // Will only show if you really drove (distance > 100m AND speed > 10km/h), or had a sleep event.
                      if ((_topSpeed > 10 && _totalDistanceKm > 0.1) || _microSleeps > 0) {
                        _showTripSummary();
                      } else {
                        Navigator.pushReplacement(
                            context,
                            MaterialPageRoute(builder: (context) => const SetupScreen())
                        );
                      }
                    },
                  ),
                ),
              ),

              Positioned(
                top: MediaQuery.of(context).padding.top + 10,
                right: 16,
                child: CircleAvatar(
                  backgroundColor: Colors.black54,
                  child: IconButton(
                    icon: Icon(_isDarkMode ? Icons.light_mode : Icons.dark_mode, color: Colors.white),
                    onPressed: () => setState(() => _isDarkMode = !_isDarkMode),
                  ),
                ),
              ),

              Positioned(
                top: MediaQuery.of(context).padding.top + 10,
                left: 75,
                right: 75,
                child: GlassCard(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  borderColor: overlayStatusColor,
                  glowColor: overlayStatusColor,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(severityIcon, color: overlayStatusColor, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          (drowsinessProvider.isDrowsy || drowsinessProvider.isSOSActive) ? "CRITICAL SAFETY ALERT" : _statusText,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: overlayStatusColor,
                            fontWeight: FontWeight.w800,
                            fontSize: 11,
                            letterSpacing: 0.5,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              if (widget.endPoint != null)
                Positioned(
                  top: MediaQuery.of(context).padding.top + 65,
                  left: 16,
                  child: GlassCard(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _timeRemainingText,
                          style: const TextStyle(
                            color: AppTheme.electricGreen,
                            fontWeight: FontWeight.w900,
                            fontSize: 20,
                            fontFamily: 'monospace',
                          ),
                        ),
                        Text(
                          _distanceRemainingText,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: 140,
                          height: 40,
                          child: ElevatedButton.icon(
                            onPressed: _isSimulating ? _stopSimulation : _startSimulation,
                            icon: Icon(_isSimulating ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 20),
                            label: Text(
                                _isSimulating
                                    ? "PAUSE"
                                    : (_simulationIndex == 0 ? "START" : "RESUME"),
                                style: const TextStyle(fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: 0.5, fontSize: 12)
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _isSimulating ? AppTheme.warningAmber : AppTheme.neonCyan,
                              elevation: 8,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                            ),
                          ),
                        ),

                        Container(
                          margin: const EdgeInsets.only(top: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white12)
                          ),
                          child: DropdownButton<int>(
                            value: _speedMultiplier,
                            underline: const SizedBox(),
                            dropdownColor: Colors.grey[900],
                            icon: const Icon(Icons.speed_rounded, color: AppTheme.neonCyan, size: 14),
                            items: [1, 2, 5, 10].map((int val) {
                              return DropdownMenuItem<int>(
                                value: val,
                                child: Text(" ${val}x Test", style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                              );
                            }).toList(),
                            onChanged: (val) {
                              setState(() {
                                _speedMultiplier = val!;
                              });
                              if (_isSimulating) {
                                _simulationTimer?.cancel();
                                _runSimulationLoop();
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              Positioned(
                top: MediaQuery.of(context).padding.top + 65,
                right: 16,
                width: 120,
                height: 160,
                child: GlassCard(
                  padding: EdgeInsets.zero,
                  borderColor: AppTheme.neonCyan,
                  child: FaceCamera(mlService: _mlService),
                ),
              ),

              Positioned(
                bottom: 125,
                right: 16,
                child: FloatingActionButton(
                  mini: true,
                  heroTag: 'recenter',
                  backgroundColor: AppTheme.neonCyan,
                  child: Icon(_isFollowMode ? Icons.my_location : Icons.location_searching, color: Colors.black),
                  onPressed: _recenterToCurrentLocation,
                ),
              ),

              DraggableScrollableSheet(
                initialChildSize: 0.12,
                minChildSize: 0.12,
                maxChildSize: 0.50,
                builder: (BuildContext context, ScrollController scrollController) {
                  return Container(
                    decoration: const BoxDecoration(
                      color: AppTheme.background,
                      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                      boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 15, spreadRadius: 2)],
                    ),
                    child: SingleChildScrollView(
                      controller: scrollController,
                      child: Column(
                        children: [
                          const SizedBox(height: 12),
                          Container(
                            width: 50,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            "SWIPE UP TO EXPAND INTERFACE",
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontSize: 10,
                              letterSpacing: 1.0,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 16),

                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16.0),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                InkWell(
                                  onTap: () {
                                    if (drowsinessProvider.isSOSActive) {
                                      drowsinessProvider.resetSOS();
                                    } else {
                                      drowsinessProvider.triggerSOS();
                                    }
                                  },
                                  borderRadius: BorderRadius.circular(12),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                                    decoration: BoxDecoration(
                                      color: drowsinessProvider.isSOSActive ? Colors.grey[900] : AppTheme.dangerRed.withOpacity(0.2),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                          color: drowsinessProvider.isSOSActive ? Colors.white30 : AppTheme.dangerRed,
                                          width: 1.5
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                            drowsinessProvider.isSOSActive ? Icons.refresh : Icons.emergency_share,
                                            color: drowsinessProvider.isSOSActive ? Colors.white : Colors.red,
                                            size: 20
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            drowsinessProvider.isSOSActive ? "RESET EMERGENCY SYSTEM" : "TRIGGER SOS DISTRESS LINK",
                                            textAlign: TextAlign.center,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 12,
                                                letterSpacing: 0.5
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 16),

                                GlassCard(
                                  padding: const EdgeInsets.all(12),
                                  child: TelematicsCard(
                                    currentSpeed: _currentSpeed,
                                    speedLimit: _ruleEngine.speedLimit,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                GlassCard(
                                  padding: const EdgeInsets.all(12),
                                  child: const EyeMetricsCard(),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 30),
                        ],
                      ),
                    ),
                  );
                },
              ),

              AlarmOverlay(isActive: drowsinessProvider.isDrowsy || drowsinessProvider.isSOSActive),
            ],
          ),
        );
      },
    );
  }
}