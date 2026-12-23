import React, { useCallback, useEffect, useRef, useState } from "react";
import {
  SafeAreaView,
  StyleSheet,
  Text,
  TouchableOpacity,
  View,
  TextInput,
  Switch,
  ScrollView,
} from "react-native";
import { StatusBar } from "expo-status-bar";
import * as Location from "expo-location";
import * as Network from "expo-network";
import { ProbeResult, runNetworkProbe } from "./src/probe";
import { enqueueProbe, flushQueue, getQueueLength } from "./src/storage";
import { HeatmapCell, OsmMap } from "./src/OsmMap";

const DEFAULT_API_BASE = "https://signalgrid-worker.quicktiptech.workers.dev";

export default function App() {
  const [tab, setTab] = useState<"map" | "probe">("map");
  const [apiBase, setApiBase] = useState(DEFAULT_API_BASE);
  const [networkFilter, setNetworkFilter] = useState<"" | "wifi" | "cellular">("");
  const [cells, setCells] = useState<HeatmapCell[]>([]);
  const [userLoc, setUserLoc] = useState({ lat: 31.5204, lng: 74.3587 });

  const [autoMonitor, setAutoMonitor] = useState(false);
  const [running, setRunning] = useState(false);
  const [lastProbe, setLastProbe] = useState<ProbeResult | null>(null);
  const [queueCount, setQueueCount] = useState(0);
  const [statusMsg, setStatusMsg] = useState("Ready to probe Wi-Fi & Cellular quality");
  const timerRef = useRef<ReturnType<typeof setInterval> | null>(null);

  const loadHeatmap = useCallback(async () => {
    try {
      const q = networkFilter ? `?network=${networkFilter}` : "";
      const res = await fetch(`${apiBase.replace(/\/$/, "")}/api/heatmap${q}`);
      const data = await res.json();
      if (Array.isArray(data.cells)) {
        setCells(data.cells);
      }
    } catch {
      // Offline — keep existing map cells
    }
  }, [apiBase, networkFilter]);

  useEffect(() => {
    getQueueLength().then(setQueueCount);
    loadHeatmap();
    Location.requestForegroundPermissionsAsync().then(({ status }) => {
      if (status === "granted") {
        Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.Balanced })
          .then((loc) => setUserLoc({ lat: loc.coords.latitude, lng: loc.coords.longitude }))
          .catch(() => {});
      }
    });
  }, [loadHeatmap]);

  useEffect(() => {
    if (autoMonitor) {
      executeProbe();
      timerRef.current = setInterval(executeProbe, 30000);
    } else if (timerRef.current) {
      clearInterval(timerRef.current);
      timerRef.current = null;
    }
    return () => {
      if (timerRef.current) clearInterval(timerRef.current);
    };
  }, [autoMonitor, apiBase]);

  async function executeProbe() {
    if (running) return;
    setRunning(true);
    setStatusMsg("Measuring GPS, latency, jitter & throughput...");

    try {
      const { status } = await Location.requestForegroundPermissionsAsync();
      let lat = userLoc.lat;
      let lng = userLoc.lng;
      let accuracy_m = 50;

      if (status === "granted") {
        const loc = await Location.getCurrentPositionAsync({
          accuracy: Location.Accuracy.Balanced,
        });
        lat = loc.coords.latitude;
        lng = loc.coords.longitude;
        accuracy_m = loc.coords.accuracy ?? 25;
        setUserLoc({ lat, lng });
      }

      const net = await Network.getNetworkStateAsync();
      let network_type: "wifi" | "cellular" | "offline" = "offline";
      if (net.isConnected) {
        network_type =
          net.type === Network.NetworkStateType.WIFI ? "wifi" : "cellular";
      }

      const result = await runNetworkProbe(apiBase, {
        device_hash: "mobile-device-01",
        lat,
        lng,
        accuracy_m,
        network_type,
        provider_name: network_type === "wifi" ? "Campus-WiFi" : "Cellular-4G",
      });

      setLastProbe(result);
      await enqueueProbe(result);
      const sync = await flushQueue(apiBase);
      setQueueCount(sync.remaining);

      if (result.is_outage) {
        setStatusMsg(`Outage detected! Queued offline (${sync.remaining} pending).`);
      } else if (sync.sent > 0) {
        setStatusMsg(`Synced ${sync.sent} probe(s) to SignalGrid Cloud.`);
        loadHeatmap();
      } else {
        setStatusMsg(`Saved locally (${sync.remaining} queued for sync).`);
      }
    } catch (err) {
      setStatusMsg(`Probe error: ${String(err)}`);
    } finally {
      setRunning(false);
    }
  }

  return (
    <SafeAreaView style={styles.container}>
      <StatusBar style="light" />
      <View style={styles.header}>
        <Text style={styles.title}>SignalGrid</Text>
        <View style={styles.tabs}>
          <TouchableOpacity
            style={[styles.tabBtn, tab === "map" && styles.tabBtnActive]}
            onPress={() => setTab("map")}
          >
            <Text style={styles.tabText}>OSM Map ({cells.length})</Text>
          </TouchableOpacity>
          <TouchableOpacity
            style={[styles.tabBtn, tab === "probe" && styles.tabBtnActive]}
            onPress={() => setTab("probe")}
          >
            <Text style={styles.tabText}>Speed Probe</Text>
          </TouchableOpacity>
        </View>
      </View>

      {tab === "map" ? (
        <View style={styles.mapWrapper}>
          <View style={styles.filterRow}>
            {(["", "wifi", "cellular"] as const).map((f) => (
              <TouchableOpacity
                key={f || "all"}
                style={[styles.pill, networkFilter === f && styles.pillActive]}
                onPress={() => setNetworkFilter(f)}
              >
                <Text style={styles.pillText}>
                  {f === "" ? "All" : f === "wifi" ? "Wi-Fi" : "Cellular"}
                </Text>
              </TouchableOpacity>
            ))}
            <TouchableOpacity style={styles.refreshBtn} onPress={loadHeatmap}>
              <Text style={styles.pillText}>Refresh</Text>
            </TouchableOpacity>
          </View>
          <OsmMap cells={cells} userLocation={userLoc} />
          <TouchableOpacity
            style={[styles.fab, running && styles.buttonDisabled]}
            onPress={executeProbe}
            disabled={running}
          >
            <Text style={styles.buttonText}>
              {running ? "Probing..." : "Probe Here & Update Map"}
            </Text>
          </TouchableOpacity>
        </View>
      ) : (
        <ScrollView contentContainerStyle={styles.probeBody}>
          <View style={styles.card}>
            <Text style={styles.label}>Edge API URL</Text>
            <TextInput
              style={styles.input}
              value={apiBase}
              onChangeText={setApiBase}
              autoCapitalize="none"
              placeholder="https://your-worker.workers.dev"
              placeholderTextColor="#64748b"
            />
            <View style={styles.row}>
              <Text style={styles.label}>Auto-Monitor (every 30s)</Text>
              <Switch value={autoMonitor} onValueChange={setAutoMonitor} />
            </View>
          </View>

          <TouchableOpacity
            style={[styles.button, running && styles.buttonDisabled]}
            onPress={executeProbe}
            disabled={running}
          >
            <Text style={styles.buttonText}>
              {running ? "Running Probe..." : "Run Quality Probe Now"}
            </Text>
          </TouchableOpacity>

          <Text style={styles.status}>{statusMsg}</Text>
          <Text style={styles.queue}>Offline Queue: {queueCount} pending</Text>

          {lastProbe && (
            <View style={styles.card}>
              <Text style={styles.cardTitle}>
                Last Probe ({lastProbe.network_type.toUpperCase()})
              </Text>
              <Text style={styles.metric}>Download: {lastProbe.download_mbps} Mbps</Text>
              <Text style={styles.metric}>Upload: {lastProbe.upload_mbps} Mbps</Text>
              <Text style={styles.metric}>
                Latency: {lastProbe.latency_ms} ms | Jitter: {lastProbe.jitter_ms} ms
              </Text>
              <Text style={styles.metric}>Packet Loss: {lastProbe.packet_loss_pct}%</Text>
              <Text style={styles.metric}>
                GPS: {lastProbe.lat.toFixed(4)}, {lastProbe.lng.toFixed(4)}
              </Text>
            </View>
          )}
        </ScrollView>
      )}
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: "#0f172a", paddingHorizontal: 14, paddingTop: 10 },
  header: {
    flexDirection: "row",
    justifyContent: "space-between",
    alignItems: "center",
    marginBottom: 10,
  },
  title: { color: "#38bdf8", fontSize: 22, fontWeight: "700" },
  tabs: { flexDirection: "row", gap: 6 },
  tabBtn: {
    backgroundColor: "#1e293b",
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 8,
  },
  tabBtnActive: { backgroundColor: "#0ea5e9" },
  tabText: { color: "#f8fafc", fontSize: 12, fontWeight: "600" },
  mapWrapper: { flex: 1, paddingBottom: 10 },
  filterRow: { flexDirection: "row", gap: 6, marginBottom: 8 },
  pill: {
    backgroundColor: "#1e293b",
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 16,
  },
  pillActive: { backgroundColor: "#0ea5e9" },
  refreshBtn: {
    marginLeft: "auto",
    backgroundColor: "#334155",
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 16,
  },
  pillText: { color: "#f8fafc", fontSize: 12, fontWeight: "600" },
  fab: {
    backgroundColor: "#0ea5e9",
    padding: 13,
    borderRadius: 10,
    alignItems: "center",
    marginTop: 10,
  },
  probeBody: { paddingBottom: 24 },
  card: { backgroundColor: "#1e293b", borderRadius: 12, padding: 14, marginBottom: 14 },
  cardTitle: { color: "#38bdf8", fontSize: 16, fontWeight: "600", marginBottom: 8 },
  label: { color: "#cbd5e1", fontSize: 13, marginBottom: 6 },
  input: {
    backgroundColor: "#0f172a",
    color: "#f8fafc",
    borderRadius: 8,
    padding: 10,
    marginBottom: 12,
    borderWidth: 1,
    borderColor: "#334155",
  },
  row: { flexDirection: "row", justifyContent: "space-between", alignItems: "center" },
  button: {
    backgroundColor: "#0ea5e9",
    padding: 14,
    borderRadius: 10,
    alignItems: "center",
    marginBottom: 10,
  },
  buttonDisabled: { opacity: 0.6 },
  buttonText: { color: "#fff", fontSize: 14, fontWeight: "700" },
  status: { color: "#e2e8f0", fontSize: 13, textAlign: "center", marginBottom: 4 },
  queue: { color: "#fbbf24", fontSize: 12, textAlign: "center", marginBottom: 12 },
  metric: { color: "#f1f5f9", fontSize: 14, marginBottom: 4 },
});
