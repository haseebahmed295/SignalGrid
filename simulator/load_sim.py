"""
SignalGrid Concurrent Load Simulator
Simulates 100 to 1,000+ simultaneous mobile users sending Wi-Fi & Cellular
quality probes with GPS coordinates across campus/city zones.

Zero external dependencies (Python 3.9+ stdlib only).
Usage:
    python simulator/load_sim.py --url http://localhost:8787 --users 250 --batches 3
"""

import argparse
import concurrent.futures
import json
import random
import time
import urllib.request

# Realistic campus/city hotspots (centered around Lahore; change to your campus lat/lng)
ZONES = [
    {"name": "Main Library (Fast Wi-Fi)", "lat": 31.5204, "lng": 74.3587, "net": "wifi", "provider": "Campus-WiFi", "dl": (25, 65), "lat_ms": (15, 45), "outage_prob": 0.02},
    {"name": "Hostel Block A (Congested)", "lat": 31.5240, "lng": 74.3620, "net": "wifi", "provider": "Hostel-WiFi", "dl": (0.8, 6.0), "lat_ms": (120, 420), "outage_prob": 0.22},
    {"name": "CS Lab Wing (Stable)", "lat": 31.5180, "lng": 74.3540, "net": "wifi", "provider": "CS-Dept-5G", "dl": (40, 95), "lat_ms": (10, 30), "outage_prob": 0.01},
    {"name": "Main Gate (4G Good)", "lat": 31.5150, "lng": 74.3650, "net": "cellular", "provider": "Jazz-4G", "dl": (12, 35), "lat_ms": (35, 85), "outage_prob": 0.05},
    {"name": "Basement Canteen (Dead Zone)", "lat": 31.5220, "lng": 74.3510, "net": "cellular", "provider": "Zong-4G", "dl": (0.2, 2.5), "lat_ms": (200, 650), "outage_prob": 0.35},
    {"name": "Sports Ground (Moderate 4G)", "lat": 31.5270, "lng": 74.3560, "net": "cellular", "provider": "Telenor-4G", "dl": (6, 18), "lat_ms": (55, 130), "outage_prob": 0.08},
]


def make_probe(user_id: int) -> dict:
    z = random.choice(ZONES)
    is_outage = random.random() < z["outage_prob"]
    # Jitter GPS slightly around the zone center (~150m spread)
    lat = z["lat"] + random.uniform(-0.0015, 0.0015)
    lng = z["lng"] + random.uniform(-0.0015, 0.0015)

    if is_outage:
        dl, ul, latency, jitter, loss = 0.0, 0.0, 0.0, 0.0, 100.0
    else:
        dl = round(random.uniform(*z["dl"]), 2)
        ul = round(dl * random.uniform(0.25, 0.6), 2)
        latency = round(random.uniform(*z["lat_ms"]), 1)
        jitter = round(random.uniform(2, latency * 0.25), 1)
        loss = round(random.choice([0.0, 0.0, 0.0, 2.0, 5.0, 10.0]), 1)

    return {
        "device_hash": f"sim-user-{user_id}",
        "lat": round(lat, 6),
        "lng": round(lng, 6),
        "accuracy_m": round(random.uniform(5, 35), 1),
        "network_type": z["net"],
        "provider_name": z["provider"],
        "download_mbps": dl,
        "upload_mbps": ul,
        "latency_ms": latency,
        "jitter_ms": jitter,
        "packet_loss_pct": loss,
        "is_outage": is_outage,
    }


def send_batch(url: str, probes: list[dict]) -> tuple[bool, float]:
    data = json.dumps(probes).encode("utf-8")
    req = urllib.request.Request(
        f"{url.rstrip('/')}/api/telemetry",
        data=data,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "SignalGrid-Simulator/1.0",
        },
        method="POST",
    )
    start = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            ok = 200 <= resp.status < 300
    except Exception:
        ok = False
    return ok, (time.perf_counter() - start) * 1000


def main():
    parser = argparse.ArgumentParser(description="SignalGrid Load Simulator")
    parser.add_argument("--url", default="http://localhost:8787", help="Worker API base URL")
    parser.add_argument("--users", type=int, default=200, help="Number of simulated users")
    parser.add_argument("--batch-size", type=int, default=5, help="Probes per HTTP request")
    parser.add_argument("--concurrency", type=int, default=25, help="Parallel worker threads")
    args = parser.parse_args()

    batches = []
    for u in range(0, args.users, args.batch_size):
        batch = [make_probe(i) for i in range(u, min(u + args.batch_size, args.users))]
        batches.append(batch)

    print(f"Simulating {args.users} users ({len(batches)} HTTP batches) -> {args.url}")
    t0 = time.perf_counter()
    ok_count = 0
    latencies = []

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.concurrency) as pool:
        futures = [pool.submit(send_batch, args.url, b) for b in batches]
        for f in concurrent.futures.as_completed(futures):
            ok, ms = f.result()
            if ok:
                ok_count += 1
            latencies.append(ms)

    elapsed = time.perf_counter() - t0
    avg_ms = sum(latencies) / max(1, len(latencies))
    print(f"Done in {elapsed:.2f}s | Success: {ok_count}/{len(batches)} batches | Avg API latency: {avg_ms:.1f}ms")


if __name__ == "__main__":
    main()
