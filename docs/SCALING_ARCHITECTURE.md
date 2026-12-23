# SignalGrid — Cloud Scaling Architecture & Engineering Analysis

This document explains how **SignalGrid** (Crowdsourced Wi-Fi & Cellular Quality Map) scales from a single-campus MVP (**10–100 users**) to city/national scale (**1,000–100,000+ simultaneous users**) without dropping telemetry or melting the database.

---

## 1. The Core Scaling Problem

When thousands of mobile devices run network quality probes simultaneously, two opposite workloads collide:
1. **High-Frequency Write Storm (Ingest):** 1,000 users sending a probe every 30s = ~33 writes/sec; 50,000 users = ~1,666 writes/sec, plus burst spikes when an ISP outage ends and offline queues flush simultaneously ("thundering herd").
2. **Heavy Geospatial Read Queries (Map):** Hundreds of users panning and zooming a live coverage map. Querying millions of raw `(lat, lng)` rows on every pan will exhaust DB CPU and I/O within seconds.

**Solution:** Strict **CQRS (Command Query Responsibility Segregation)** — decouple the **Write Path**, **Compute/Aggregation Path**, and **Read Path**.

---

## 2. End-to-End Architecture

```mermaid
flowchart LR
    M["Mobile Apps (1K-100K+)\nWi-Fi / 4G / 5G + GPS"] -->|Batched POST + Offline Retry| CF["Cloudflare Workers\n(Global Edge Ingest & Speed Probe)"]
    CF -->|Async Enqueue| Q["Cloudflare Queues / SQS\n(Burst Buffer)"]
    Q -->|Batch Consume| W["Aggregation Worker\n(H3 Hex Snap + Outlier Filter)"]
    W -->|Bulk Upsert| DB[("Supabase PostgreSQL\n+ PostGIS")]
    DB -->|Pre-Aggregated Hex Grid| CACHE["Cloudflare Edge Cache\n(15-30s TTL)"]
    CACHE --> UI["Live Web & Mobile Map\n(Viewport Hex Queries)"]
```

---

## 3. Scaling Bottlenecks & How We Solve Each

### A. Speed-Test Bandwidth Costs & Latency
* **Problem:** Running speed tests against a single origin server in `us-east-1` gives inaccurate latency for users in Asia/Europe and saturates origin bandwidth.
* **Solution:** Host `/ping`, `/download`, and `/upload` probes on **Cloudflare Workers** (300+ global edge PoPs). Users test against the nearest edge node, measuring true last-mile Wi-Fi/Cellular quality with near-zero server egress cost.

### B. Write Spikes & "Thundering Herd" After Outages
* **Problem:** When campus Wi-Fi or a cellular tower recovers from a 10-minute outage, 2,000 phones flush their offline queues at the exact same second.
* **Solution:**
  1. **Client-Side Batching & Jitter:** Mobile apps batch up to 20 probes per HTTP request and add randomized exponential backoff (`1s..30s`) on reconnect.
  2. **Queue Buffering:** The Edge Ingest API validates the payload, pushes it into **Cloudflare Queues**, and returns `202 Accepted` in `<20ms`. The database never sees the spike directly.
  3. **Batch Consumer Writes:** Workers pull batches of 100–500 messages and execute a single bulk `INSERT` / `UPSERT` into PostgreSQL.

### C. Geospatial Map Queries at Scale (Why H3 Hexagons?)
* **Problem:** Rendering 500,000 raw GPS pins crashes mobile browsers and forces full-table geospatial scans.
* **Solution:** Snap every `(lat, lng)` to an **H3 Hexagonal Spatial Index** (or fixed ~100m geohash/grid cell):
  * **Resolution 9 (~170m edge):** Campus/neighborhood view.
  * **Resolution 7 (~1.2km edge):** City-wide view.
  * Each cell stores **running aggregates** (`sample_count`, `avg_download_mbps`, `avg_latency_ms`, `avg_jitter_ms`, `packet_loss_pct`, `outage_count`) partitioned by `network_type` (`wifi` vs `cellular`) and `carrier_or_ssid`.
  * **Incremental Math:** Updating an average doesn't require re-scanning old rows:
    $$\text{new\_avg} = \frac{\text{old\_avg} \times N + \text{new\_val}}{N + 1}$$

### D. Database Growth & Time-Series Partitioning
* **Problem:** Raw telemetry grows fast (10,000 users × 100 probes/day = 1M rows/day ≈ 30M rows/month).
* **Solution:**
  * **Time Partitioning:** Partition `telemetry_raw` by day/week (PostgreSQL native partitioning or TimescaleDB hypertables).
  * **Data Retention & Rollups:** Keep raw rows for 14–30 days; archive older data into cheap object storage (Cloudflare R2 / S3) as Parquet files, while keeping hourly/daily hex rollups indefinitely.
  * **Connection Pooling:** Use **Supabase Supavisor / PgBouncer** in transaction mode so thousands of serverless Worker invocations never exhaust PostgreSQL's `max_connections`.

### E. Read-Path Scaling (Serving 10,000 Concurrent Map Viewers)
* **Problem:** Every pan/zoom on the map hits the database.
* **Solution:**
  * Snap map viewport queries to coarse bounding tiles and cache responses at the **Cloudflare Edge Cache** for `15–30 seconds`.
  * Result: **99%+ cache hit ratio** — 10,000 simultaneous map viewers generate only a handful of database queries per minute.

---

## 4. Scaling Tiers Summary

| Scale Tier | Concurrent Users | Write Rate | Architecture Adjustments Needed |
| :--- | :--- | :--- | :--- |
| **MVP (Lab Demo)** | 10 – 500 | 1 – 20 req/s | Cloudflare Worker → Direct Supabase RPC (PostGIS grid upsert) + 15s Edge Cache |
| **Campus / City** | 1,000 – 10,000 | 30 – 350 req/s | Add **Cloudflare Queues** batching + PgBouncer pooling + daily table partitions |
| **Regional / National** | 50,000 – 100,000+ | 1,500+ req/s | Multi-region read replicas, TimescaleDB/ClickHouse for analytics, R2 cold archive, strict per-device rate limiting |

---

## 5. Security, Privacy & Data Integrity
* **GPS Privacy:** Raw coordinates are snapped to ~100m grid cells before public display; no user PII or device MAC addresses are stored (only an anonymous rotating `device_hash`).
* **Anti-Spoofing / Outlier Filtering:** Workers reject impossible readings (e.g., `download_mbps > 5000`, `latency_ms < 0`, or GPS accuracy `> 150m`).
* **Rate Limiting:** Cloudflare Edge rate limiting (`max 10 req/min per IP/device_hash`) prevents abuse.
