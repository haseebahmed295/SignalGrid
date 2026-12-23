export interface Env {
  SUPABASE_URL?: string;
  SUPABASE_SERVICE_ROLE_KEY?: string;
}

interface TelemetryProbe {
  device_hash: string;
  lat: number;
  lng: number;
  accuracy_m?: number;
  network_type: "wifi" | "cellular" | "offline";
  provider_name?: string;
  signal_dbm?: number;
  download_mbps: number;
  upload_mbps: number;
  latency_ms: number;
  jitter_ms: number;
  packet_loss_pct: number;
  dns_ms?: number;
  is_outage?: boolean;
  recorded_at?: string;
}

interface GridAggregate {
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
  updated_at: string;
}

// Local in-memory fallback store so `wrangler dev` works out-of-the-box without Supabase keys
const memoryGrid = new Map<string, GridAggregate>();
const memoryHourly = new Map<
  string,
  {
    day_of_week: number;
    hour_of_day: number;
    network_type: string;
    samples: number;
    total_dl: number;
    total_lat: number;
    outages: number;
  }
>();

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization",
};

function jsonResponse(data: unknown, status = 200, extraHeaders: Record<string, string> = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json",
      ...CORS_HEADERS,
      ...extraHeaders,
    },
  });
}

function validateProbe(p: TelemetryProbe): string | null {
  if (typeof p.lat !== "number" || p.lat < -90 || p.lat > 90) return "Invalid lat";
  if (typeof p.lng !== "number" || p.lng < -180 || p.lng > 180) return "Invalid lng";
  if (!["wifi", "cellular", "offline"].includes(p.network_type)) return "Invalid network_type";
  if (p.download_mbps < 0 || p.download_mbps > 10000) return "Outlier download_mbps";
  if (p.latency_ms < 0 || p.latency_ms > 30000) return "Outlier latency_ms";
  return null;
}

function computeQualityScore(p: TelemetryProbe): number {
  if (p.is_outage) return 0;
  const dlScore = (Math.min(p.download_mbps, 50) / 50) * 50;
  const latScore = (Math.max(0, 300 - p.latency_ms) / 300) * 30;
  const lossScore = (Math.max(0, 100 - p.packet_loss_pct * 5) / 100) * 20;
  return Math.max(0, Math.min(100, dlScore + latScore + lossScore));
}

function ingestIntoMemory(p: TelemetryProbe) {
  const now = p.recorded_at ? new Date(p.recorded_at) : new Date();
  const hKey = `${now.getUTCDay()}:${now.getUTCHours()}:${p.network_type}`;
  const h = memoryHourly.get(hKey) ?? {
    day_of_week: now.getUTCDay(),
    hour_of_day: now.getUTCHours(),
    network_type: p.network_type,
    samples: 0,
    total_dl: 0,
    total_lat: 0,
    outages: 0,
  };
  h.samples += 1;
  h.total_dl += p.download_mbps;
  h.total_lat += p.latency_ms;
  if (p.is_outage) h.outages += 1;
  memoryHourly.set(hKey, h);

  if (p.network_type !== "wifi" && p.network_type !== "cellular") return;

  const cellLat = Math.round(p.lat * 1000) / 1000;
  const cellLng = Math.round(p.lng * 1000) / 1000;
  const gridId = `${cellLat.toFixed(3)}:${cellLng.toFixed(3)}`;
  const provider = (p.provider_name || "Unknown").trim() || "Unknown";
  const key = `${gridId}|${p.network_type}|${provider}`;
  const score = computeQualityScore(p);

  const prev = memoryGrid.get(key);
  if (!prev) {
    memoryGrid.set(key, {
      grid_id: gridId,
      network_type: p.network_type,
      provider_name: provider,
      center_lat: cellLat,
      center_lng: cellLng,
      sample_count: 1,
      outage_count: p.is_outage ? 1 : 0,
      avg_download_mbps: p.download_mbps,
      avg_upload_mbps: p.upload_mbps,
      avg_latency_ms: p.latency_ms,
      avg_jitter_ms: p.jitter_ms,
      avg_packet_loss_pct: p.packet_loss_pct,
      quality_score: score,
      updated_at: now.toISOString(),
    });
    return;
  }

  const n = prev.sample_count;
  prev.sample_count = n + 1;
  prev.outage_count += p.is_outage ? 1 : 0;
  prev.avg_download_mbps = (prev.avg_download_mbps * n + p.download_mbps) / (n + 1);
  prev.avg_upload_mbps = (prev.avg_upload_mbps * n + p.upload_mbps) / (n + 1);
  prev.avg_latency_ms = (prev.avg_latency_ms * n + p.latency_ms) / (n + 1);
  prev.avg_jitter_ms = (prev.avg_jitter_ms * n + p.jitter_ms) / (n + 1);
  prev.avg_packet_loss_pct = (prev.avg_packet_loss_pct * n + p.packet_loss_pct) / (n + 1);
  prev.quality_score = (prev.quality_score * n + score) / (n + 1);
  prev.updated_at = now.toISOString();
}

function supabaseHeaders(env: Env, includeJson = false): Record<string, string> {
  const key = env.SUPABASE_SERVICE_ROLE_KEY!;
  const headers: Record<string, string> = { apikey: key };
  if (key.startsWith("eyJ")) {
    headers.Authorization = `Bearer ${key}`;
  }
  if (includeJson) {
    headers["Content-Type"] = "application/json";
  }
  return headers;
}

async function ingestIntoSupabase(env: Env, probe: TelemetryProbe) {
  const res = await fetch(`${env.SUPABASE_URL}/rest/v1/rpc/ingest_probe`, {
    method: "POST",
    headers: supabaseHeaders(env, true),
    body: JSON.stringify({
      p_device_hash: probe.device_hash || "anon",
      p_lat: probe.lat,
      p_lng: probe.lng,
      p_accuracy_m: probe.accuracy_m ?? null,
      p_network_type: probe.network_type,
      p_provider_name: probe.provider_name ?? "Unknown",
      p_signal_dbm: probe.signal_dbm ?? null,
      p_download_mbps: probe.download_mbps,
      p_upload_mbps: probe.upload_mbps,
      p_latency_ms: probe.latency_ms,
      p_jitter_ms: probe.jitter_ms,
      p_packet_loss_pct: probe.packet_loss_pct,
      p_dns_ms: probe.dns_ms ?? 0,
      p_is_outage: Boolean(probe.is_outage),
    }),
  });
  if (!res.ok) {
    throw new Error(`Supabase RPC failed: ${res.status} ${await res.text()}`);
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const useSupabase = Boolean(env.SUPABASE_URL && env.SUPABASE_SERVICE_ROLE_KEY);

    // 1. Edge Speed-Test: Ping
    if (url.pathname === "/probe/ping" && request.method === "GET") {
      return jsonResponse({ ok: true, ts: Date.now() }, 200, {
        "Cache-Control": "no-store",
      });
    }

    // 2. Edge Speed-Test: Download (default 512 KB, max 5 MB)
    if (url.pathname === "/probe/download" && request.method === "GET") {
      const requested = Number(url.searchParams.get("bytes") || 524288);
      const size = Math.max(16384, Math.min(requested, 5 * 1024 * 1024));
      const payload = new Uint8Array(size);
      return new Response(payload, {
        status: 200,
        headers: {
          "Content-Type": "application/octet-stream",
          "Content-Length": String(size),
          "Cache-Control": "no-store",
          ...CORS_HEADERS,
        },
      });
    }

    // 3. Edge Speed-Test: Upload
    if (url.pathname === "/probe/upload" && request.method === "POST") {
      const buf = await request.arrayBuffer();
      return jsonResponse(
        { received_bytes: buf.byteLength, ts: Date.now() },
        200,
        { "Cache-Control": "no-store" }
      );
    }

    // 4. Telemetry Ingestion (supports single probe or batch array)
    if (url.pathname === "/api/telemetry" && request.method === "POST") {
      let body: unknown;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ error: "Invalid JSON" }, 400);
      }

      const probes: TelemetryProbe[] = Array.isArray(body) ? body : [body as TelemetryProbe];
      if (probes.length === 0 || probes.length > 200) {
        return jsonResponse({ error: "Batch must contain 1..200 probes" }, 400);
      }

      let accepted = 0;
      const errors: string[] = [];

      for (const p of probes) {
        const err = validateProbe(p);
        if (err) {
          errors.push(err);
          continue;
        }
        if (useSupabase) {
          await ingestIntoSupabase(env, p);
        } else {
          ingestIntoMemory(p);
        }
        accepted += 1;
      }

      return jsonResponse(
        { accepted, rejected: errors.length, mode: useSupabase ? "supabase" : "memory" },
        202
      );
    }

    // 5. Geospatial Heatmap Query (cached at Edge for 15s)
    if (url.pathname === "/api/heatmap" && request.method === "GET") {
      const network = url.searchParams.get("network"); // optional: wifi | cellular

      if (useSupabase) {
        const filter = network ? `&network_type=eq.${encodeURIComponent(network)}` : "";
        const res = await fetch(
          `${env.SUPABASE_URL}/rest/v1/grid_aggregates?select=*${filter}&limit=2000`,
          { headers: supabaseHeaders(env) }
        );
        const rows = await res.json();
        return jsonResponse({ cells: rows, mode: "supabase" }, 200, {
          "Cache-Control": "public, max-age=15",
        });
      }

      let cells = Array.from(memoryGrid.values());
      if (network === "wifi" || network === "cellular") {
        cells = cells.filter((c) => c.network_type === network);
      }
      return jsonResponse({ cells, mode: "memory" }, 200, {
        "Cache-Control": "public, max-age=5",
      });
    }

    // 6. Time-of-Day Heatmap Query
    if (url.pathname === "/api/hourly" && request.method === "GET") {
      if (useSupabase) {
        const res = await fetch(`${env.SUPABASE_URL}/rest/v1/hourly_heatmap?select=*`, {
          headers: supabaseHeaders(env),
        });
        const rows = await res.json();
        return jsonResponse({ hourly: rows, mode: "supabase" }, 200, {
          "Cache-Control": "public, max-age=30",
        });
      }

      const hourly = Array.from(memoryHourly.values()).map((h) => ({
        day_of_week: h.day_of_week,
        hour_of_day: h.hour_of_day,
        network_type: h.network_type,
        samples: h.samples,
        avg_download_mbps: Number((h.total_dl / h.samples).toFixed(2)),
        avg_latency_ms: Number((h.total_lat / h.samples).toFixed(1)),
        outages: h.outages,
      }));
      return jsonResponse({ hourly, mode: "memory" }, 200);
    }

    return jsonResponse({
      service: "SignalGrid Edge API",
      endpoints: [
        "GET /probe/ping",
        "GET /probe/download?bytes=524288",
        "POST /probe/upload",
        "POST /api/telemetry",
        "GET /api/heatmap?network=wifi|cellular",
        "GET /api/hourly",
      ],
    });
  },
};
