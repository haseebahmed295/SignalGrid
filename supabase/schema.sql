-- SignalGrid — Supabase (PostgreSQL + PostGIS) Schema
-- Run this in your Supabase SQL Editor to set up the database.

-- 1. Enable PostGIS for geospatial indexing & viewport queries
create extension if not exists postgis;

-- 2. Raw Telemetry Table (append-only log of probes + outage events)
create table if not exists public.telemetry_raw (
  id bigint generated always as identity primary key,
  device_hash text not null,
  recorded_at timestamptz not null default now(),
  lat double precision not null,
  lng double precision not null,
  accuracy_m double precision,
  grid_id text not null,                 -- ~110m spatial cell ID (e.g. "31.520:74.358")
  network_type text not null check (network_type in ('wifi', 'cellular', 'offline')),
  provider_name text default 'Unknown',  -- Wi-Fi SSID or Cellular Carrier
  signal_dbm integer,                    -- Signal strength if available
  download_mbps double precision default 0,
  upload_mbps double precision default 0,
  latency_ms double precision default 0,
  jitter_ms double precision default 0,
  packet_loss_pct double precision default 0,
  dns_ms double precision default 0,
  is_outage boolean not null default false,
  geom geography(Point, 4326) generated always as (
    st_setsrid(st_makepoint(lng, lat), 4326)::geography
  ) stored
);

create index if not exists idx_telemetry_recorded_at on public.telemetry_raw (recorded_at desc);
create index if not exists idx_telemetry_grid_id on public.telemetry_raw (grid_id);
create index if not exists idx_telemetry_geom on public.telemetry_raw using gist (geom);

-- 3. Pre-Aggregated Spatial Grid Table (Fast Read Layer for Heatmap)
-- One row per (~110m cell, network_type, provider_name)
create table if not exists public.grid_aggregates (
  grid_id text not null,
  network_type text not null check (network_type in ('wifi', 'cellular')),
  provider_name text not null default 'All',
  center_lat double precision not null,
  center_lng double precision not null,
  sample_count integer not null default 0,
  outage_count integer not null default 0,
  avg_download_mbps double precision not null default 0,
  avg_upload_mbps double precision not null default 0,
  avg_latency_ms double precision not null default 0,
  avg_jitter_ms double precision not null default 0,
  avg_packet_loss_pct double precision not null default 0,
  quality_score double precision not null default 0, -- 0..100 composite score
  updated_at timestamptz not null default now(),
  primary key (grid_id, network_type, provider_name)
);

create index if not exists idx_grid_agg_lat_lng on public.grid_aggregates (center_lat, center_lng);
create index if not exists idx_grid_agg_network on public.grid_aggregates (network_type);

-- 4. Atomic Incremental Upsert RPC (called by Cloudflare Worker)
create or replace function public.ingest_probe(
  p_device_hash text,
  p_lat double precision,
  p_lng double precision,
  p_accuracy_m double precision,
  p_network_type text,
  p_provider_name text,
  p_signal_dbm integer,
  p_download_mbps double precision,
  p_upload_mbps double precision,
  p_latency_ms double precision,
  p_jitter_ms double precision,
  p_packet_loss_pct double precision,
  p_dns_ms double precision,
  p_is_outage boolean
) returns void
language plpgsql
security definer
as $$
declare
  v_cell_lat double precision := round(p_lat::numeric, 3)::double precision; -- ~111m grid
  v_cell_lng double precision := round(p_lng::numeric, 3)::double precision;
  v_grid_id text := to_char(v_cell_lat, 'FM990.000') || ':' || to_char(v_cell_lng, 'FM990.000');
  v_provider text := coalesce(nullif(trim(p_provider_name), ''), 'Unknown');
  v_score double precision;
begin
  -- Insert raw probe
  insert into public.telemetry_raw (
    device_hash, lat, lng, accuracy_m, grid_id,
    network_type, provider_name, signal_dbm,
    download_mbps, upload_mbps, latency_ms, jitter_ms,
    packet_loss_pct, dns_ms, is_outage
  ) values (
    p_device_hash, p_lat, p_lng, p_accuracy_m, v_grid_id,
    p_network_type, v_provider, p_signal_dbm,
    p_download_mbps, p_upload_mbps, p_latency_ms, p_jitter_ms,
    p_packet_loss_pct, p_dns_ms, p_is_outage
  );

  -- Skip aggregate update if network_type is 'offline'
  if p_network_type not in ('wifi', 'cellular') then
    return;
  end if;

  -- Compute composite quality score (0..100)
  if p_is_outage then
    v_score := 0;
  else
    v_score := greatest(0, least(100,
      (least(p_download_mbps, 50) / 50.0) * 50.0 +
      (greatest(0, 300 - p_latency_ms) / 300.0) * 30.0 +
      (greatest(0, 100 - p_packet_loss_pct * 5) / 100.0) * 20.0
    ));
  end if;

  -- Incremental O(1) upsert into grid_aggregates
  insert into public.grid_aggregates (
    grid_id, network_type, provider_name, center_lat, center_lng,
    sample_count, outage_count,
    avg_download_mbps, avg_upload_mbps, avg_latency_ms,
    avg_jitter_ms, avg_packet_loss_pct, quality_score, updated_at
  ) values (
    v_grid_id, p_network_type, v_provider, v_cell_lat, v_cell_lng,
    1, case when p_is_outage then 1 else 0 end,
    p_download_mbps, p_upload_mbps, p_latency_ms,
    p_jitter_ms, p_packet_loss_pct, v_score, now()
  )
  on conflict (grid_id, network_type, provider_name) do update set
    sample_count = grid_aggregates.sample_count + 1,
    outage_count = grid_aggregates.outage_count + (case when p_is_outage then 1 else 0 end),
    avg_download_mbps = (grid_aggregates.avg_download_mbps * grid_aggregates.sample_count + p_download_mbps) / (grid_aggregates.sample_count + 1),
    avg_upload_mbps = (grid_aggregates.avg_upload_mbps * grid_aggregates.sample_count + p_upload_mbps) / (grid_aggregates.sample_count + 1),
    avg_latency_ms = (grid_aggregates.avg_latency_ms * grid_aggregates.sample_count + p_latency_ms) / (grid_aggregates.sample_count + 1),
    avg_jitter_ms = (grid_aggregates.avg_jitter_ms * grid_aggregates.sample_count + p_jitter_ms) / (grid_aggregates.sample_count + 1),
    avg_packet_loss_pct = (grid_aggregates.avg_packet_loss_pct * grid_aggregates.sample_count + p_packet_loss_pct) / (grid_aggregates.sample_count + 1),
    quality_score = (grid_aggregates.quality_score * grid_aggregates.sample_count + v_score) / (grid_aggregates.sample_count + 1),
    updated_at = now();
end;
$$;

-- 5. Time-of-Day Heatmap View (Hour 0..23 x Day 0..6)
create or replace view public.hourly_heatmap as
select
  extract(dow from recorded_at)::int as day_of_week,
  extract(hour from recorded_at)::int as hour_of_day,
  network_type,
  count(*) as samples,
  round(avg(download_mbps)::numeric, 2) as avg_download_mbps,
  round(avg(latency_ms)::numeric, 1) as avg_latency_ms,
  sum(case when is_outage then 1 else 0 end) as outages
from public.telemetry_raw
where recorded_at > now() - interval '14 days'
group by 1, 2, 3;

-- 6. Row Level Security (public read for aggregates, service-role write via Worker)
alter table public.telemetry_raw enable row level security;
alter table public.grid_aggregates enable row level security;

create policy "Public read grid aggregates"
  on public.grid_aggregates for select using (true);
