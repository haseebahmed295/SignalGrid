import React, { useMemo } from "react";
import { StyleSheet, View } from "react-native";
import { WebView } from "react-native-webview";

export interface HeatmapCell {
  grid_id: string;
  network_type: "wifi" | "cellular";
  provider_name: string;
  center_lat: number;
  center_lng: number;
  sample_count: number;
  outage_count: number;
  avg_download_mbps: number;
  avg_upload_mbps: number;
  avg_latency_ms: number;
  avg_jitter_ms: number;
  avg_packet_loss_pct: number;
  quality_score: number;
}

interface OsmMapProps {
  cells: HeatmapCell[];
  userLocation: { lat: number; lng: number };
}

export function OsmMap({ cells, userLocation }: OsmMapProps) {
  const html = useMemo(() => {
    const safeCells = JSON.stringify(cells);
    const { lat, lng } = userLocation;

    return `<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
  <link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css" />
  <script src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js"></script>
  <style>
    html, body, #map { height: 100%; width: 100%; margin: 0; padding: 0; background: #0f172a; }
    .legend {
      position: fixed; bottom: 12px; right: 12px; z-index: 999;
      background: rgba(15, 23, 42, 0.9); color: #f8fafc;
      padding: 8px 10px; border-radius: 8px; font: 11px/1.5 system-ui, sans-serif;
      border: 1px solid #334155;
    }
    .dot { display: inline-block; width: 8px; height: 8px; border-radius: 50%; margin-right: 5px; }
  </style>
</head>
<body>
  <div id="map"></div>
  <div class="legend">
    <strong>OSM Quality</strong><br/>
    <span class="dot" style="background:#22c55e"></span>Fast (75+)<br/>
    <span class="dot" style="background:#eab308"></span>Moderate (40-74)<br/>
    <span class="dot" style="background:#ef4444"></span>Slow/Outage (&lt;40)
  </div>
  <script>
    const map = L.map('map', { zoomControl: true }).setView([${lat}, ${lng}], 13);
    L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
      maxZoom: 19,
      attribution: '&copy; OpenStreetMap contributors'
    }).addTo(map);

    // Current user GPS marker
    L.circleMarker([${lat}, ${lng}], {
      radius: 7,
      color: '#ffffff',
      weight: 2,
      fillColor: '#0ea5e9',
      fillOpacity: 1
    }).addTo(map).bindPopup('<strong>Your Location</strong>');

    const cells = ${safeCells};
    function scoreColor(s) {
      if (s >= 75) return '#22c55e';
      if (s >= 40) return '#eab308';
      return '#ef4444';
    }

    cells.forEach(c => {
      const color = scoreColor(c.quality_score);
      L.circle([c.center_lat, c.center_lng], {
        radius: 80,
        color: color,
        fillColor: color,
        fillOpacity: 0.45,
        weight: 1.5
      }).addTo(map).bindPopup(
        '<div style="font:12px/1.4 system-ui">' +
        '<strong>' + c.provider_name + '</strong> (' + c.network_type.toUpperCase() + ')<br/>' +
        'Score: <b>' + c.quality_score.toFixed(1) + '/100</b><br/>' +
        'DL: ' + c.avg_download_mbps.toFixed(2) + ' Mbps | UL: ' + c.avg_upload_mbps.toFixed(2) + ' Mbps<br/>' +
        'Latency: ' + c.avg_latency_ms.toFixed(0) + ' ms | Loss: ' + c.avg_packet_loss_pct.toFixed(1) + '%<br/>' +
        'Samples: ' + c.sample_count + ' | Outages: ' + c.outage_count +
        '</div>'
      );
    });
  </script>
</body>
</html>`;
  }, [cells, userLocation.lat, userLocation.lng]);

  return (
    <View style={styles.container}>
      <WebView
        originWhitelist={["*"]}
        source={{ html }}
        style={styles.webview}
        javaScriptEnabled
        domStorageEnabled
      />
    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, borderRadius: 12, overflow: "hidden", borderWidth: 1, borderColor: "#334155" },
  webview: { flex: 1, backgroundColor: "#0f172a" },
});
