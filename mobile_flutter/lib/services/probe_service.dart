import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class HeatmapCell {
  final String gridId;
  final String networkType;
  final String providerName;
  final double centerLat;
  final double centerLng;
  final int sampleCount;
  final int outageCount;
  final double avgDownloadMbps;
  final double avgUploadMbps;
  final double avgLatencyMs;
  final double avgJitterMs;
  final double avgPacketLossPct;
  final double qualityScore;

  HeatmapCell({
    required this.gridId,
    required this.networkType,
    required this.providerName,
    required this.centerLat,
    required this.centerLng,
    required this.sampleCount,
    required this.outageCount,
    required this.avgDownloadMbps,
    required this.avgUploadMbps,
    required this.avgLatencyMs,
    required this.avgJitterMs,
    required this.avgPacketLossPct,
    required this.qualityScore,
  });

  factory HeatmapCell.fromJson(Map<String, dynamic> j) => HeatmapCell(
        gridId: j['grid_id'] ?? '',
        networkType: j['network_type'] ?? 'wifi',
        providerName: j['provider_name'] ?? 'Unknown',
        centerLat: (j['center_lat'] as num).toDouble(),
        centerLng: (j['center_lng'] as num).toDouble(),
        sampleCount: (j['sample_count'] as num).toInt(),
        outageCount: (j['outage_count'] as num).toInt(),
        avgDownloadMbps: (j['avg_download_mbps'] as num).toDouble(),
        avgUploadMbps: (j['avg_upload_mbps'] as num).toDouble(),
        avgLatencyMs: (j['avg_latency_ms'] as num).toDouble(),
        avgJitterMs: (j['avg_jitter_ms'] as num).toDouble(),
        avgPacketLossPct: (j['avg_packet_loss_pct'] as num).toDouble(),
        qualityScore: (j['quality_score'] as num).toDouble(),
      );
}

class ProbeResult {
  final String deviceHash;
  final double lat;
  final double lng;
  final double accuracyM;
  final String networkType;
  final String providerName;
  final double downloadMbps;
  final double uploadMbps;
  final double latencyMs;
  final double jitterMs;
  final double packetLossPct;
  final bool isOutage;
  final String recordedAt;

  ProbeResult({
    required this.deviceHash,
    required this.lat,
    required this.lng,
    required this.accuracyM,
    required this.networkType,
    required this.providerName,
    required this.downloadMbps,
    required this.uploadMbps,
    required this.latencyMs,
    required this.jitterMs,
    required this.packetLossPct,
    required this.isOutage,
    required this.recordedAt,
  });

  double get qualityScore {
    if (isOutage) return 0;
    final dlScore = (downloadMbps.clamp(0, 50) / 50.0) * 50.0;
    final latScore = ((300.0 - latencyMs).clamp(0, 300) / 300.0) * 30.0;
    final lossScore = ((100.0 - packetLossPct * 5.0).clamp(0, 100) / 100.0) * 20.0;
    return (dlScore + latScore + lossScore).clamp(0, 100);
  }

  Map<String, dynamic> toJson() => {
        'device_hash': deviceHash,
        'lat': lat,
        'lng': lng,
        'accuracy_m': accuracyM,
        'network_type': networkType,
        'provider_name': providerName,
        'download_mbps': downloadMbps,
        'upload_mbps': uploadMbps,
        'latency_ms': latencyMs,
        'jitter_ms': jitterMs,
        'packet_loss_pct': packetLossPct,
        'is_outage': isOutage,
        'recorded_at': recordedAt,
      };

  factory ProbeResult.fromJson(Map<String, dynamic> j) => ProbeResult(
        deviceHash: j['device_hash'] ?? 'flutter-device-01',
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
        accuracyM: (j['accuracy_m'] as num?)?.toDouble() ?? 25.0,
        networkType: j['network_type'] ?? 'wifi',
        providerName: j['provider_name'] ?? 'Unknown',
        downloadMbps: (j['download_mbps'] as num).toDouble(),
        uploadMbps: (j['upload_mbps'] as num).toDouble(),
        latencyMs: (j['latency_ms'] as num).toDouble(),
        jitterMs: (j['jitter_ms'] as num).toDouble(),
        packetLossPct: (j['packet_loss_pct'] as num).toDouble(),
        isOutage: j['is_outage'] == true,
        recordedAt: j['recorded_at'] ?? '',
      );
}

class ProbeService {
  static const _queueKey = 'signalgrid_offline_queue_v1';
  static const _historyKey = 'signalgrid_probe_history_v1';
  static Map<String, String> get _headers =>
      kIsWeb ? const {} : const {'User-Agent': 'SignalGrid-Flutter/1.0'};

  static Future<List<HeatmapCell>> fetchHeatmap(
    String apiBase, {
    String? networkFilter,
  }) async {
    final q = (networkFilter != null && networkFilter.isNotEmpty)
        ? '?network=$networkFilter'
        : '';
    final uri = Uri.parse('${apiBase.replaceAll(RegExp(r'/$'), '')}/api/heatmap$q');
    final res = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return [];
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final cells = (data['cells'] as List<dynamic>? ?? []);
    return cells.map((e) => HeatmapCell.fromJson(e as Map<String, dynamic>)).toList();
  }

  static Future<ProbeResult> runProbe({
    required String apiBase,
    required double lat,
    required double lng,
    required double accuracyM,
    required String networkType,
    required String providerName,
  }) async {
    final base = apiBase.replaceAll(RegExp(r'/$'), '');
    final now = DateTime.now().toUtc().toIso8601String();

    if (networkType == 'offline') {
      return ProbeResult(
        deviceHash: 'flutter-device-01',
        lat: lat,
        lng: lng,
        accuracyM: accuracyM,
        networkType: 'offline',
        providerName: providerName,
        downloadMbps: 0,
        uploadMbps: 0,
        latencyMs: 0,
        jitterMs: 0,
        packetLossPct: 100,
        isOutage: true,
        recordedAt: now,
      );
    }

    // 1. Latency, Jitter & Packet Loss (5 sequential pings)
    final rtts = <double>[];
    const attempts = 5;
    for (int i = 0; i < attempts; i++) {
      final sw = Stopwatch()..start();
      try {
        final res = await http
            .get(Uri.parse('$base/probe/ping?t=${DateTime.now().millisecondsSinceEpoch}'),
                headers: _headers)
            .timeout(const Duration(seconds: 4));
        sw.stop();
        if (res.statusCode == 200) {
          rtts.add(sw.elapsedMilliseconds.toDouble());
        }
      } catch (_) {}
    }

    final packetLoss = ((attempts - rtts.length) / attempts) * 100.0;
    if (rtts.isEmpty) {
      return ProbeResult(
        deviceHash: 'flutter-device-01',
        lat: lat,
        lng: lng,
        accuracyM: accuracyM,
        networkType: networkType,
        providerName: providerName,
        downloadMbps: 0,
        uploadMbps: 0,
        latencyMs: 0,
        jitterMs: 0,
        packetLossPct: 100,
        isOutage: true,
        recordedAt: now,
      );
    }

    final avgLatency = rtts.reduce((a, b) => a + b) / rtts.length;
    double jitterSum = 0;
    for (int i = 1; i < rtts.length; i++) {
      jitterSum += (rtts[i] - rtts[i - 1]).abs();
    }
    final jitter = rtts.length > 1 ? jitterSum / (rtts.length - 1) : 0.0;

    // 2. Download Speed (512 KB chunk)
    double dlMbps = 0;
    try {
      final sw = Stopwatch()..start();
      final res = await http
          .get(Uri.parse('$base/probe/download?bytes=524288'), headers: _headers)
          .timeout(const Duration(seconds: 10));
      sw.stop();
      if (res.statusCode == 200) {
        final sec = (sw.elapsedMilliseconds / 1000.0).clamp(0.01, 60.0);
        dlMbps = (res.bodyBytes.length * 8) / sec / 1000000.0;
      }
    } catch (_) {}

    // 3. Upload Speed (256 KB chunk)
    double ulMbps = 0;
    try {
      final payload = 'x' * 262144;
      final sw = Stopwatch()..start();
      final res = await http
          .post(Uri.parse('$base/probe/upload'), headers: _headers, body: payload)
          .timeout(const Duration(seconds: 10));
      sw.stop();
      if (res.statusCode == 200) {
        final sec = (sw.elapsedMilliseconds / 1000.0).clamp(0.01, 60.0);
        ulMbps = (payload.length * 8) / sec / 1000000.0;
      }
    } catch (_) {}

    return ProbeResult(
      deviceHash: 'flutter-device-01',
      lat: lat,
      lng: lng,
      accuracyM: accuracyM,
      networkType: networkType,
      providerName: providerName,
      downloadMbps: double.parse(dlMbps.toStringAsFixed(2)),
      uploadMbps: double.parse(ulMbps.toStringAsFixed(2)),
      latencyMs: double.parse(avgLatency.toStringAsFixed(1)),
      jitterMs: double.parse(jitter.toStringAsFixed(1)),
      packetLossPct: double.parse(packetLoss.toStringAsFixed(1)),
      isOutage: false,
      recordedAt: now,
    );
  }

  static Future<List<ProbeResult>> loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyKey);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.map((e) => ProbeResult.fromJson(e as Map<String, dynamic>)).toList();
  }

  static Future<List<ProbeResult>> appendHistory(ProbeResult probe) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadHistory();
    current.add(probe);
    final trimmed = current.length > 20 ? current.sublist(current.length - 20) : current;
    await prefs.setString(
      _historyKey,
      jsonEncode(trimmed.map((e) => e.toJson()).toList()),
    );
    return trimmed;
  }

  static Future<int> enqueue(ProbeResult probe) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_queueKey);
    final list = raw != null ? (jsonDecode(raw) as List<dynamic>) : <dynamic>[];
    list.add(probe.toJson());
    final trimmed = list.length > 200 ? list.sublist(list.length - 200) : list;
    await prefs.setString(_queueKey, jsonEncode(trimmed));
    return trimmed.length;
  }

  static Future<int> getQueueLength() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_queueKey);
    return raw != null ? (jsonDecode(raw) as List<dynamic>).length : 0;
  }

  static Future<({int sent, int remaining})> flushQueue(String apiBase) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_queueKey);
    final list = raw != null ? (jsonDecode(raw) as List<dynamic>) : <dynamic>[];
    if (list.isEmpty) return (sent: 0, remaining: 0);

    try {
      final uri = Uri.parse('${apiBase.replaceAll(RegExp(r'/$'), '')}/api/telemetry');
      final res = await http
          .post(
            uri,
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: jsonEncode(list),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        await prefs.remove(_queueKey);
        return (sent: list.length, remaining: 0);
      }
    } catch (_) {}
    return (sent: 0, remaining: list.length);
  }
}
