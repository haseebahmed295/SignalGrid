export interface ProbeResult {
  device_hash: string;
  lat: number;
  lng: number;
  accuracy_m: number;
  network_type: "wifi" | "cellular" | "offline";
  provider_name: string;
  download_mbps: number;
  upload_mbps: number;
  latency_ms: number;
  jitter_ms: number;
  packet_loss_pct: number;
  is_outage: boolean;
  recorded_at: string;
}

async function fetchWithTimeout(url: string, options: RequestInit = {}, timeoutMs = 6000) {
  const controller = new AbortController();
  const id = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, { ...options, signal: controller.signal });
  } finally {
    clearTimeout(id);
  }
}

export async function runNetworkProbe(
  apiBase: string,
  meta: {
    device_hash: string;
    lat: number;
    lng: number;
    accuracy_m: number;
    network_type: "wifi" | "cellular" | "offline";
    provider_name: string;
  }
): Promise<ProbeResult> {
  const recorded_at = new Date().toISOString();

  if (meta.network_type === "offline") {
    return {
      ...meta,
      download_mbps: 0,
      upload_mbps: 0,
      latency_ms: 0,
      jitter_ms: 0,
      packet_loss_pct: 100,
      is_outage: true,
      recorded_at,
    };
  }

  // 1. Latency, Jitter & Packet Loss (5 sequential pings)
  const rtts: number[] = [];
  const attempts = 5;
  for (let i = 0; i < attempts; i++) {
    const start = Date.now();
    try {
      const res = await fetchWithTimeout(`${apiBase}/probe/ping?t=${start}`, {}, 4000);
      if (res.ok) rtts.push(Date.now() - start);
    } catch {
      // dropped packet
    }
  }

  const packet_loss_pct = Number((((attempts - rtts.length) / attempts) * 100).toFixed(1));
  if (rtts.length === 0) {
    return {
      ...meta,
      download_mbps: 0,
      upload_mbps: 0,
      latency_ms: 0,
      jitter_ms: 0,
      packet_loss_pct: 100,
      is_outage: true,
      recorded_at,
    };
  }

  const latency_ms = Number((rtts.reduce((a, b) => a + b, 0) / rtts.length).toFixed(1));
  let jitterSum = 0;
  for (let i = 1; i < rtts.length; i++) {
    jitterSum += Math.abs(rtts[i] - rtts[i - 1]);
  }
  const jitter_ms = rtts.length > 1 ? Number((jitterSum / (rtts.length - 1)).toFixed(1)) : 0;

  // 2. Download Speed (512 KB chunk to stay data-friendly on cellular)
  let download_mbps = 0;
  try {
    const dlBytes = 524288;
    const dlStart = Date.now();
    const res = await fetchWithTimeout(`${apiBase}/probe/download?bytes=${dlBytes}`, {}, 10000);
    const buf = await res.arrayBuffer();
    const sec = Math.max(0.01, (Date.now() - dlStart) / 1000);
    download_mbps = Number(((buf.byteLength * 8) / sec / 1_000_000).toFixed(2));
  } catch {
    download_mbps = 0;
  }

  // 3. Upload Speed (256 KB chunk)
  let upload_mbps = 0;
  try {
    const payload = "x".repeat(262144);
    const ulStart = Date.now();
    const res = await fetchWithTimeout(
      `${apiBase}/probe/upload`,
      { method: "POST", body: payload },
      10000
    );
    if (res.ok) {
      const sec = Math.max(0.01, (Date.now() - ulStart) / 1000);
      upload_mbps = Number(((payload.length * 8) / sec / 1_000_000).toFixed(2));
    }
  } catch {
    upload_mbps = 0;
  }

  return {
    ...meta,
    download_mbps,
    upload_mbps,
    latency_ms,
    jitter_ms,
    packet_loss_pct,
    is_outage: false,
    recorded_at,
  };
}
