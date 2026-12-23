# SignalGrid — Crowdsourced Wi-Fi & Cellular Quality Map

A cloud-scale mobile + edge platform that measures real internet quality (download/upload Mbps, latency, jitter, packet loss, and downtime) across **Wi-Fi** and **Cellular (4G/5G)** with GPS tagging, aggregates readings into spatial coverage zones, and renders a live interactive heatmap.

---

## Project Structure

- [`docs/SCALING_ARCHITECTURE.md`](docs/SCALING_ARCHITECTURE.md) — Detailed scaling blueprint (10 → 1,000 → 100,000+ simultaneous users, queue buffering, spatial aggregation, edge caching).
- [`supabase/schema.sql`](supabase/schema.sql) — PostgreSQL + PostGIS schema, O(1) incremental grid upsert RPC, and hourly heatmap view.
- [`worker/`](worker/) — Cloudflare Worker edge API (`/probe/ping`, `/probe/download`, `/probe/upload`, `/api/telemetry`, `/api/heatmap`, `/api/hourly`). Works with Supabase or an automatic local in-memory fallback.
- [`mobile/`](mobile/) — React Native (Expo) mobile app with GPS, Wi-Fi/Cellular detection, real quality probing, and an offline-first retry queue.
- [`web/index.html`](web/index.html) — Live interactive Leaflet coverage heatmap dashboard.
- [`simulator/load_sim.py`](simulator/load_sim.py) — Python load generator simulating 100–1,000+ simultaneous mobile users.

---

## Quick Start (Local Demo in 2 Minutes)

### 1. Start the Cloudflare Worker Edge API
```powershell
cd worker
npm install
npm run dev
```
This starts the API at `http://localhost:8787` (using the built-in in-memory store until you add Supabase secrets).

### 2. Simulate 200+ Simultaneous Mobile Users
In a second terminal:
```powershell
python simulator/load_sim.py --url http://localhost:8787 --users 300
```

### 3. Open the Live Heatmap Dashboard
Open `web/index.html` in your browser (it auto-connects to `http://localhost:8787` and refreshes every 5 seconds).

### 4. Run the Mobile App on Your Phone (Expo Go)
```powershell
cd mobile
npm install
npx expo start
```
Scan the QR code with **Expo Go**, update the Edge API URL to your machine's LAN IP (or deployed Cloudflare Worker URL), and tap **Run Quality Probe Now**.

---

## Deploying to Production (Cloudflare + Supabase)
1. Create a free Supabase project and run [`supabase/schema.sql`](supabase/schema.sql) in the SQL Editor.
2. In `worker/`, set your secrets and deploy:
   ```powershell
   npx wrangler secret put SUPABASE_URL
   npx wrangler secret put SUPABASE_SERVICE_ROLE_KEY
   npm run deploy
   ```
