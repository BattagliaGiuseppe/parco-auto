import { NextRequest, NextResponse } from "next/server";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
const VERSION = "p2.9.5.3.1";
const MAX_BODY_BYTES = 16 * 1024;
const noStore = { "Cache-Control": "no-store" };
function reply(body: unknown, status = 200) {
  return NextResponse.json(body, { status, headers: noStore });
}
export async function GET() {
  return reply({ contract: "connected_bridge_heartbeat", version: VERSION, authentication: { header: "x-bridge-key" }, heartbeat_seconds: 30, offline_after_seconds: 90 });
}
export async function POST(request: NextRequest) {
  const bridgeKey = request.headers.get("x-bridge-key")?.trim();
  if (!bridgeKey || bridgeKey.length < 20 || bridgeKey.length > 256) return reply({ error: "Bridge Key non valida." }, 401);
  if (Number(request.headers.get("content-length") || 0) > MAX_BODY_BYTES) return reply({ error: "Payload troppo grande." }, 413);
  let raw: unknown;
  try {
    const reader = request.body?.getReader();
    if (!reader) return reply({ error: "Payload mancante." }, 400);
    const decoder = new TextDecoder();
    let size = 0;
    let body = "";
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX_BODY_BYTES) { await reader.cancel(); return reply({ error: "Payload troppo grande." }, 413); }
      body += decoder.decode(value, { stream: true });
    }
    raw = JSON.parse(body + decoder.decode());
  } catch { return reply({ error: "JSON non valido." }, 400); }
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return reply({ error: "Payload health non valido." }, 400);
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) return reply({ error: "Configurazione server incompleta." }, 500);
  try {
    const response = await fetch(`${url}/rest/v1/rpc/touch_connected_bridge_health`, {
      method: "POST",
      headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify({ p_bridge_key: bridgeKey, p_health: raw }),
      cache: "no-store",
      signal: AbortSignal.timeout(10000),
    });
    const data = await response.json();
    if (!response.ok) {
      const message = String(data?.message || "");
      if (/bridge key|credenziale bridge|bridge non attivo|bridge non trovato/i.test(message)) return reply({ error: "Bridge non autorizzato." }, 401);
      if (response.status >= 500) return reply({ error: "Servizio heartbeat non disponibile." }, 503);
      return reply({ error: "Heartbeat rifiutato." }, 400);
    }
    if (data?.ok !== true) return reply({ error: "Risposta heartbeat non valida." }, 502);
    return reply(data);
  } catch { return reply({ error: "Servizio heartbeat non disponibile." }, 503); }
}
