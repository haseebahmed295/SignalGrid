import AsyncStorage from "@react-native-async-storage/async-storage";
import { ProbeResult } from "./probe";

const QUEUE_KEY = "signalgrid_offline_queue_v1";

export async function enqueueProbe(probe: ProbeResult): Promise<number> {
  const raw = await AsyncStorage.getItem(QUEUE_KEY);
  const list: ProbeResult[] = raw ? JSON.parse(raw) : [];
  list.push(probe);
  // Cap local queue to 200 items to protect device storage
  const trimmed = list.slice(-200);
  await AsyncStorage.setItem(QUEUE_KEY, JSON.stringify(trimmed));
  return trimmed.length;
}

export async function getQueueLength(): Promise<number> {
  const raw = await AsyncStorage.getItem(QUEUE_KEY);
  return raw ? JSON.parse(raw).length : 0;
}

export async function flushQueue(apiBase: string): Promise<{ sent: number; remaining: number }> {
  const raw = await AsyncStorage.getItem(QUEUE_KEY);
  const list: ProbeResult[] = raw ? JSON.parse(raw) : [];
  if (list.length === 0) return { sent: 0, remaining: 0 };

  try {
    const res = await fetch(`${apiBase}/api/telemetry`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(list),
    });
    if (res.ok) {
      await AsyncStorage.removeItem(QUEUE_KEY);
      return { sent: list.length, remaining: 0 };
    }
  } catch {
    // Still offline — keep queued for next sync
  }
  return { sent: 0, remaining: list.length };
}
