import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'services/location_service.dart';
import 'services/probe_service.dart';
import 'theme/app_theme.dart';
import 'widgets/permission_sheet.dart';
import 'widgets/quality_ring.dart';

const String kDefaultApiBase = 'https://signalgrid-worker.quicktiptech.workers.dev';
const LatLng kFallbackCenter = LatLng(31.5204, 74.3587);

void main() {
  runApp(const SignalGridApp());
}

class SignalGridApp extends StatelessWidget {
  const SignalGridApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SignalGrid',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: const SignalGridHome(),
    );
  }
}

class SignalGridHome extends StatefulWidget {
  const SignalGridHome({super.key});

  @override
  State<SignalGridHome> createState() => _SignalGridHomeState();
}

class _SignalGridHomeState extends State<SignalGridHome> with WidgetsBindingObserver {
  int _tabIndex = 0; // 0 = Map, 1 = Zones, 2 = Monitor
  final _mapController = MapController();
  final _apiController = TextEditingController(text: kDefaultApiBase);
  final _locationManager = LocationManager();

  // Live Location & Permission state
  LocationAccessState _locationAccess = LocationAccessState.checking;
  Position? _currentPosition;
  bool _hasCenteredOnUser = false;

  // Live Network Connectivity state
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  String _liveNetworkType = 'checking'; // 'wifi' | 'cellular' | 'offline' | 'checking'

  // Cloud Map & Probe state
  String _networkFilter = ''; // '' | 'wifi' | 'cellular'
  List<HeatmapCell> _cells = [];
  bool _loadingMap = false;
  HeatmapCell? _selectedCell;

  // Probing & History
  bool _probing = false;
  bool _autoMonitor = false;
  Timer? _autoTimer;
  List<ProbeResult> _history = [];
  int _queueCount = 0;
  String _statusLine = 'Ready to measure your live connection';
  bool _cardExpanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connSub?.cancel();
    _autoTimer?.cancel();
    _locationManager.dispose();
    _apiController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Re-check GPS permissions when returning from OS Settings
    if (state == AppLifecycleState.resumed) {
      _refreshLocationPermission(promptIfDenied: false);
    }
  }

  Future<void> _bootstrap() async {
    _history = await ProbeService.loadHistory();
    _queueCount = await ProbeService.getQueueLength();
    if (mounted) setState(() {});

    // 1. Live network connectivity listener
    final initialConn = await Connectivity().checkConnectivity();
    _applyConnectivity(initialConn);
    _connSub = Connectivity().onConnectivityChanged.listen(_applyConnectivity);

    // 2. Ask for proper GPS permission and start live tracking
    await _refreshLocationPermission(promptIfDenied: true);

    // 3. Load cloud coverage map
    await _loadHeatmap();
  }

  void _applyConnectivity(List<ConnectivityResult> results) {
    String next = 'offline';
    if (results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet)) {
      next = 'wifi';
    } else if (results.contains(ConnectivityResult.mobile)) {
      next = 'cellular';
    }
    if (mounted && next != _liveNetworkType) {
      setState(() => _liveNetworkType = next);
      if (next != 'offline' && _queueCount > 0) {
        _flushOfflineQueue();
      }
    }
  }

  Future<void> _refreshLocationPermission({required bool promptIfDenied}) async {
    final access = promptIfDenied
        ? await _locationManager.requestAccess()
        : await _locationManager.checkAccess();

    if (!mounted) return;
    setState(() => _locationAccess = access);

    if (access == LocationAccessState.granted) {
      final fix = await _locationManager.getCurrentFix();
      if (mounted && fix != null) {
        setState(() => _currentPosition = fix);
        if (!_hasCenteredOnUser && _tabIndex == 0) {
          _hasCenteredOnUser = true;
          _moveMap(LatLng(fix.latitude, fix.longitude), zoom: 15.0);
        }
      }
      _locationManager.startTracking((pos) {
        if (!mounted) return;
        setState(() => _currentPosition = pos);
        if (!_hasCenteredOnUser && _tabIndex == 0) {
          _hasCenteredOnUser = true;
          _moveMap(LatLng(pos.latitude, pos.longitude), zoom: 15.0);
        }
      });
    }
  }

  void _moveMap(LatLng target, {double zoom = 15.0}) {
    try {
      _mapController.move(target, zoom);
    } catch (_) {}
  }

  Future<void> _loadHeatmap() async {
    if (_loadingMap) return;
    setState(() => _loadingMap = true);
    try {
      final cells = await ProbeService.fetchHeatmap(
        _apiController.text.trim(),
        networkFilter: _networkFilter,
      );
      if (mounted) {
        setState(() => _cells = cells);
      }
    } catch (_) {
      // Offline — keep previously cached cells
    } finally {
      if (mounted) setState(() => _loadingMap = false);
    }
  }

  Future<void> _flushOfflineQueue() async {
    final sync = await ProbeService.flushQueue(_apiController.text.trim());
    if (!mounted) return;
    setState(() => _queueCount = sync.remaining);
    if (sync.sent > 0) {
      setState(() => _statusLine = 'Synced ${sync.sent} queued probe(s) to cloud');
      await _loadHeatmap();
    }
  }

  Future<void> _runProbe() async {
    if (_probing) return;

    // Require real location permission before probing so GPS coordinates are accurate
    if (_locationAccess != LocationAccessState.granted) {
      await _refreshLocationPermission(promptIfDenied: true);
      if (_locationAccess != LocationAccessState.granted) {
        setState(() => _statusLine = 'Location permission is required to tag your probe');
        return;
      }
    }

    setState(() {
      _probing = true;
      _statusLine = 'Locking GPS & testing latency, jitter, DL/UL...';
    });

    try {
      Position? pos = _currentPosition ?? await _locationManager.getCurrentFix();
      if (pos != null && mounted) {
        setState(() => _currentPosition = pos);
      }

      final lat = pos?.latitude ?? kFallbackCenter.latitude;
      final lng = pos?.longitude ?? kFallbackCenter.longitude;
      final acc = pos?.accuracy ?? 50.0;

      final conn = await Connectivity().checkConnectivity();
      _applyConnectivity(conn);
      final netType = _liveNetworkType == 'checking' ? 'wifi' : _liveNetworkType;

      final result = await ProbeService.runProbe(
        apiBase: _apiController.text.trim(),
        lat: lat,
        lng: lng,
        accuracyM: acc,
        networkType: netType,
        providerName: netType == 'wifi'
            ? 'Wi-Fi Network'
            : netType == 'cellular'
                ? 'Cellular Data'
                : 'Offline',
      );

      final updatedHistory = await ProbeService.appendHistory(result);
      await ProbeService.enqueue(result);
      final sync = await ProbeService.flushQueue(_apiController.text.trim());

      if (mounted) {
        setState(() {
          _history = updatedHistory;
          _queueCount = sync.remaining;
          if (result.isOutage) {
            _statusLine = 'Outage logged at your location (${sync.remaining} queued)';
          } else if (sync.sent > 0) {
            _statusLine =
                '${result.downloadMbps} Mbps down • ${result.latencyMs.round()} ms • Synced';
          } else {
            _statusLine = 'Saved offline (${sync.remaining} queued for cloud sync)';
          }
        });
      }

      if (sync.sent > 0) await _loadHeatmap();
    } catch (e) {
      if (mounted) setState(() => _statusLine = 'Probe failed: $e');
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  void _toggleAutoMonitor(bool enabled) {
    setState(() => _autoMonitor = enabled);
    _autoTimer?.cancel();
    if (enabled) {
      _runProbe();
      _autoTimer = Timer.periodic(const Duration(seconds: 30), (_) => _runProbe());
    }
  }

  LatLng get _activeUserLatLng => _currentPosition != null
      ? LatLng(_currentPosition!.latitude, _currentPosition!.longitude)
      : kFallbackCenter;

  ProbeResult? get _latestProbe => _history.isEmpty ? null : _history.last;

  String get _networkLabel {
    switch (_liveNetworkType) {
      case 'wifi':
        return 'Wi-Fi';
      case 'cellular':
        return 'Cellular';
      case 'offline':
        return 'Offline';
      default:
        return 'Checking';
    }
  }

  Color get _networkStatusColor {
    switch (_liveNetworkType) {
      case 'wifi':
        return AppColors.good;
      case 'cellular':
        return AppColors.accent;
      case 'offline':
        return AppColors.poor;
      default:
        return AppColors.inkSubtle;
    }
  }

  String _formatCoords(Position? p) {
    if (p == null) {
      if (_locationAccess == LocationAccessState.granted) {
        return 'Acquiring exact GPS lock...';
      }
      return 'Location permission needed';
    }
    final latDir = p.latitude >= 0 ? 'N' : 'S';
    final lngDir = p.longitude >= 0 ? 'E' : 'W';
    return '${p.latitude.abs().toStringAsFixed(5)}° $latDir, '
        '${p.longitude.abs().toStringAsFixed(5)}° $lngDir  •  ±${p.accuracy.round()}m';
  }

  // ---------------------------------------------------------------------------
  // TAB 0: FULL-BLEED DAYLIGHT OSM OPERATIONS MAP (Image 5 + Image 2 inspired)
  // ---------------------------------------------------------------------------
  Widget _buildMapTab() {
    final latest = _latestProbe;
    final hasGps = _currentPosition != null;

    return Stack(
      children: [
        // 1. Full-bleed crisp daylight OSM map (CartoDB Voyager)
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: _activeUserLatLng,
            initialZoom: hasGps ? 15.0 : 13.0,
            onTap: (_, _) {
              if (_selectedCell != null) setState(() => _selectedCell = null);
            },
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.signalgrid.mobile',
            ),

            // Soft coverage heat zones
            CircleLayer(
              circles: [
                ..._cells.map((c) {
                  final color = AppColors.qualityColor(c.qualityScore);
                  final isSelected = _selectedCell?.gridId == c.gridId &&
                      _selectedCell?.providerName == c.providerName;
                  return CircleMarker(
                    point: LatLng(c.centerLat, c.centerLng),
                    radius: isSelected ? 105 : 85,
                    useRadiusInMeter: true,
                    color: color.withValues(alpha: isSelected ? 0.28 : 0.16),
                    borderColor: color.withValues(alpha: isSelected ? 0.9 : 0.45),
                    borderStrokeWidth: isSelected ? 2.2 : 1.2,
                  );
                }),
                // Exact user GPS accuracy halo (real accuracy in meters)
                if (hasGps)
                  CircleMarker(
                    point: _activeUserLatLng,
                    radius: _currentPosition!.accuracy.clamp(12, 120),
                    useRadiusInMeter: true,
                    color: AppColors.accent.withValues(alpha: 0.14),
                    borderColor: AppColors.accent.withValues(alpha: 0.45),
                    borderStrokeWidth: 1.5,
                  ),
              ],
            ),

            // Dark charcoal cluster badges (Image 5 style) + Live User Marker
            MarkerLayer(
              markers: [
                ..._cells.map((c) {
                  final isSelected = _selectedCell?.gridId == c.gridId &&
                      _selectedCell?.providerName == c.providerName;
                  final dotColor = AppColors.qualityColor(c.qualityScore);
                  return Marker(
                    point: LatLng(c.centerLat, c.centerLng),
                    width: 40,
                    height: 40,
                    child: GestureDetector(
                      onTap: () {
                        setState(() => _selectedCell = c);
                        _moveMap(LatLng(c.centerLat, c.centerLng), zoom: 15.2);
                      },
                      child: Center(
                        child: Container(
                          width: isSelected ? 34 : 28,
                          height: isSelected ? 34 : 28,
                          decoration: BoxDecoration(
                            color: AppColors.ink,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isSelected ? AppColors.accent : Colors.white,
                              width: 2.2,
                            ),
                            boxShadow: AppShadows.pill,
                          ),
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Text(
                                '${c.qualityScore.round()}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Positioned(
                                right: 1,
                                top: 1,
                                child: Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: dotColor,
                                    shape: BoxShape.circle,
                                    border: Border.all(color: AppColors.ink, width: 1),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }),

                // Live User Exact Position Marker (rovr coral-orange center node)
                if (hasGps)
                  Marker(
                    point: _activeUserLatLng,
                    width: 130,
                    height: 62,
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppColors.ink,
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: AppShadows.pill,
                          ),
                          child: Text(
                            latest != null
                                ? 'YOU • ${latest.downloadMbps.toStringAsFixed(1)}M'
                                : 'YOU • $_networkLabel',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: AppColors.accent,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 3),
                            boxShadow: AppShadows.pill,
                          ),
                          child: const Icon(Icons.wifi_tethering, color: Colors.white, size: 14),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),

        // 2. Top Floating HUD Bar (Brand + Live Status + Segmented Filter)
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    // Brand + Live Network Status pill
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.border),
                        boxShadow: AppShadows.pill,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 26,
                            height: 26,
                            decoration: BoxDecoration(
                              color: AppColors.accent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.cell_tower, color: Colors.white, size: 15),
                          ),
                          const SizedBox(width: 8),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text(
                                'SignalGrid',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.ink,
                                  height: 1.05,
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: _networkStatusColor,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '$_networkLabel • ${_cells.length} zones',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.inkMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    // Segmented Filter Pill (All | Wi-Fi | Cell)
                    Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.border),
                        boxShadow: AppShadows.pill,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final item in const [
                            ('', 'All'),
                            ('wifi', 'Wi-Fi'),
                            ('cellular', 'Cell'),
                          ])
                            GestureDetector(
                              onTap: () {
                                setState(() {
                                  _networkFilter = item.$1;
                                  _selectedCell = null;
                                });
                                _loadHeatmap();
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: _networkFilter == item.$1
                                      ? AppColors.ink
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(9),
                                ),
                                child: Text(
                                  item.$2,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: _networkFilter == item.$1
                                        ? Colors.white
                                        : AppColors.inkMuted,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // Proper GPS Permission Prompt when needed
                PermissionBanner(
                  state: _locationAccess,
                  onRequestPermission: () => _refreshLocationPermission(promptIfDenied: true),
                  onOpenLocationSettings: _locationManager.openLocationSettings,
                  onOpenAppSettings: _locationManager.openAppSettings,
                ),
              ],
            ),
          ),
        ),

        // 3. Right Floating Map Action Buttons (Recenter GPS & Refresh)
        Positioned(
          right: 14,
          bottom: _selectedCell != null ? 250 : (_cardExpanded ? 290 : 210),
          child: Column(
            children: [
              _MapIconButton(
                icon: Icons.my_location,
                tooltip: 'Center on my exact location',
                accent: hasGps,
                onTap: () async {
                  if (_locationAccess != LocationAccessState.granted) {
                    await _refreshLocationPermission(promptIfDenied: true);
                    return;
                  }
                  final fix = await _locationManager.getCurrentFix();
                  if (fix != null && mounted) {
                    setState(() => _currentPosition = fix);
                    _moveMap(LatLng(fix.latitude, fix.longitude), zoom: 16.0);
                  }
                },
              ),
              const SizedBox(height: 8),
              _MapIconButton(
                icon: _loadingMap ? Icons.sync : Icons.refresh,
                tooltip: 'Refresh cloud heatmap',
                onTap: _loadHeatmap,
              ),
            ],
          ),
        ),

        // 4. Bottom Floating Card: Selected Zone Inspector OR User Exact Location & Status Card
        Positioned(
          left: 14,
          right: 14,
          bottom: 12,
          child: _selectedCell != null
              ? _buildSelectedZoneCard(_selectedCell!)
              : _buildUserStatusCard(),
        ),
      ],
    );
  }

  Widget _buildUserStatusCard() {
    final latest = _latestProbe;
    final recentSpeeds = _history.map((e) => e.downloadMbps).toList();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
        boxShadow: AppShadows.floatingCard,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top row: Circular Quality Ring + Exact Location & Network Status
          Row(
            children: [
              QualityRing(score: latest?.qualityScore, size: 60, strokeWidth: 5.5),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Your Location',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: AppColors.ink,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: _networkStatusColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _networkLabel,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: _networkStatusColor,
                            ),
                          ),
                        ),
                        const Spacer(),
                        GestureDetector(
                          onTap: () => setState(() => _cardExpanded = !_cardExpanded),
                          child: Icon(
                            _cardExpanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
                            color: AppColors.inkMuted,
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _formatCoords(_currentPosition),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.inkMuted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _statusLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          // Expandable section: Last 6 Probes bar chart (Image 5 style) + detailed metrics
          if (_cardExpanded) ...[
            const Divider(height: 20, color: AppColors.border),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'LAST 6 PROBES (DOWNLOAD MBPS)',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppColors.inkMuted,
                    letterSpacing: 0.5,
                  ),
                ),
                if (latest != null)
                  Text(
                    'UL ${latest.uploadMbps}M • Jitter ${latest.jitterMs}ms • Loss ${latest.packetLossPct}%',
                    style: const TextStyle(fontSize: 10.5, color: AppColors.inkMuted),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            RecentProbesBarChart(valuesMbps: recentSpeeds),
          ],

          const SizedBox(height: 12),

          // Action Row: Auto-Monitor toggle + Primary Coral-Orange "Probe Here" CTA
          Row(
            children: [
              Expanded(
                flex: 4,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _autoMonitor ? AppColors.accent : AppColors.ink,
                    side: BorderSide(
                      color: _autoMonitor ? AppColors.accent : AppColors.border,
                    ),
                    backgroundColor: _autoMonitor ? AppColors.accentSoft : AppColors.surface,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => _toggleAutoMonitor(!_autoMonitor),
                  icon: Icon(_autoMonitor ? Icons.pause_circle : Icons.radar, size: 17),
                  label: Text(
                    _autoMonitor ? 'Auto ON' : 'Auto 30s',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 6,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _probing ? null : _runProbe,
                  icon: Icon(_probing ? Icons.hourglass_top : Icons.speed, size: 17),
                  label: Text(
                    _probing ? 'Testing...' : 'Probe Here',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSelectedZoneCard(HeatmapCell c) {
    final badgeColor = AppColors.qualityColor(c.qualityScore);
    final badgeSoft = AppColors.qualitySoftColor(c.qualityScore);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
        boxShadow: AppShadows.floatingCard,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.providerName,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                    Text(
                      'Zone ${c.gridId} • ${c.networkType.toUpperCase()}',
                      style: const TextStyle(fontSize: 12, color: AppColors.inkMuted),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeSoft,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  AppColors.qualityLabel(c.qualityScore),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 18, color: AppColors.inkMuted),
                onPressed: () => setState(() => _selectedCell = null),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              QualityRing(score: c.qualityScore, size: 68, strokeWidth: 6),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  children: [
                    _kvRow('Download', '${c.avgDownloadMbps.toStringAsFixed(2)} Mbps'),
                    _kvRow('Upload', '${c.avgUploadMbps.toStringAsFixed(2)} Mbps'),
                    _kvRow('Latency / Jitter',
                        '${c.avgLatencyMs.toStringAsFixed(0)} ms / ${c.avgJitterMs.toStringAsFixed(0)} ms'),
                    _kvRow('Packet Loss', '${c.avgPacketLossPct.toStringAsFixed(1)}%'),
                    _kvRow('Samples / Outages', '${c.sampleCount} / ${c.outageCount}'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kvRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 12, color: AppColors.inkMuted)),
          Text(
            value,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: ZONES QUALITY RANKING (Image 5 left-panel "ZONE UTILIZATION" style)
  // ---------------------------------------------------------------------------
  Widget _buildZonesTab() {
    final fast = _cells.where((c) => c.qualityScore >= 75).length;
    final mod = _cells.where((c) => c.qualityScore >= 40 && c.qualityScore < 75).length;
    final slow = _cells.where((c) => c.qualityScore < 40).length;
    final sorted = [..._cells]..sort((a, b) => b.qualityScore.compareTo(a.qualityScore));

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Row(
              children: [
                const Text(
                  'Coverage Zones',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: AppColors.ink,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_cells.length} total',
                  style: const TextStyle(fontSize: 13, color: AppColors.inkMuted),
                ),
              ],
            ),
          ),
          // 3-stat summary card (mirroring Image 5 "Fleet now" header)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                children: [
                  _zoneStat('Fast', fast, AppColors.good),
                  _zoneStat('Moderate', mod, AppColors.moderate),
                  _zoneStat('Slow / Down', slow, AppColors.poor),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: sorted.isEmpty
                ? Center(
                    child: Text(
                      _loadingMap
                          ? 'Loading zones from SignalGrid Cloud...'
                          : 'No zones mapped yet. Run a probe from the Map tab.',
                      style: const TextStyle(color: AppColors.inkMuted),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    itemCount: sorted.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final c = sorted[idx];
                      final color = AppColors.qualityColor(c.qualityScore);
                      return InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          setState(() {
                            _selectedCell = c;
                            _tabIndex = 0;
                          });
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            _moveMap(LatLng(c.centerLat, c.centerLng), zoom: 15.5);
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${c.providerName} (${c.networkType.toUpperCase()})',
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.ink,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '${c.qualityScore.round()}%',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: color,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: (c.qualityScore / 100).clamp(0.0, 1.0),
                                  minHeight: 6,
                                  backgroundColor: AppColors.surfaceMuted,
                                  color: color,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '${c.avgDownloadMbps.toStringAsFixed(1)} Mbps down • '
                                '${c.avgLatencyMs.round()} ms • ${c.sampleCount} probes'
                                '${c.outageCount > 0 ? ' • ${c.outageCount} outages' : ''}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AppColors.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _zoneStat(String label, int count, Color dotColor) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Text(label, style: const TextStyle(fontSize: 11, color: AppColors.inkMuted)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$count',
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 2: LIVE MONITOR, GPS DIAGNOSTICS & CLOUD SYNC SETTINGS
  // ---------------------------------------------------------------------------
  Widget _buildMonitorTab() {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Device Status & Monitor',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppColors.ink),
          ),
          const SizedBox(height: 12),

          // Live GPS & Permission Status Card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'EXACT LOCATION & PERMISSIONS',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.inkMuted,
                  ),
                ),
                const SizedBox(height: 10),
                _kvRow('GPS Permission', _locationAccess.name.toUpperCase()),
                _kvRow('Network Status', _networkLabel),
                _kvRow(
                  'Latitude',
                  _currentPosition?.latitude.toStringAsFixed(6) ?? 'Unavailable',
                ),
                _kvRow(
                  'Longitude',
                  _currentPosition?.longitude.toStringAsFixed(6) ?? 'Unavailable',
                ),
                _kvRow(
                  'Accuracy',
                  _currentPosition != null
                      ? '±${_currentPosition!.accuracy.toStringAsFixed(1)} m'
                      : '--',
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _refreshLocationPermission(promptIfDenied: true),
                        child: const Text('Refresh GPS'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _locationManager.openAppSettings,
                        child: const Text('App Settings'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Cloud Edge Endpoint & Auto-Monitor
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'CLOUD SYNC & PROBE ENGINE',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.inkMuted,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _apiController,
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    labelText: 'Cloudflare Worker URL',
                    filled: true,
                    fillColor: AppColors.surfaceMuted,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Auto-Monitor (every 30s)',
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Continuously maps Wi-Fi & cellular quality as you move',
                            style: TextStyle(fontSize: 12, color: AppColors.inkMuted),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      activeThumbColor: AppColors.accent,
                      value: _autoMonitor,
                      onChanged: _toggleAutoMonitor,
                    ),
                  ],
                ),
                const Divider(color: AppColors.border),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Offline queue: $_queueCount pending',
                      style: const TextStyle(fontSize: 13, color: AppColors.inkMuted),
                    ),
                    TextButton(
                      onPressed: _queueCount > 0 ? _flushOfflineQueue : null,
                      child: const Text('Sync Now'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Recent Local Probe Log
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'RECENT PROBES',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.inkMuted,
                  ),
                ),
                const SizedBox(height: 10),
                RecentProbesBarChart(
                  valuesMbps: _history.map((e) => e.downloadMbps).toList(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _buildMapTab(),
          _buildZonesTab(),
          _buildMonitorTab(),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(top: BorderSide(color: AppColors.border)),
        ),
        child: NavigationBar(
          height: 64,
          backgroundColor: AppColors.surface,
          indicatorColor: AppColors.accentSoft,
          selectedIndex: _tabIndex,
          onDestinationSelected: (i) => setState(() => _tabIndex = i),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.map_outlined),
              selectedIcon: Icon(Icons.map, color: AppColors.accent),
              label: 'Live Map',
            ),
            NavigationDestination(
              icon: Icon(Icons.bar_chart_outlined),
              selectedIcon: Icon(Icons.bar_chart, color: AppColors.accent),
              label: 'Zones',
            ),
            NavigationDestination(
              icon: Icon(Icons.radar_outlined),
              selectedIcon: Icon(Icons.radar, color: AppColors.accent),
              label: 'Monitor',
            ),
          ],
        ),
      ),
    );
  }
}

class _MapIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool accent;

  const _MapIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        elevation: 0,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border),
              boxShadow: AppShadows.pill,
            ),
            child: Icon(
              icon,
              size: 20,
              color: accent ? AppColors.accent : AppColors.ink,
            ),
          ),
        ),
      ),
    );
  }
}
