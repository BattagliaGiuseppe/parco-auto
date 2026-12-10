import { NextRequest, NextResponse } from "next/server";
import { DEFAULT_LOGGER_ADAPTER_ID, listLoggerAdapters, normalizeLoggerPayload } from "@/lib/connected/logger-adapters";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const CONTRACT_VERSION = "p2.9.5.2.4";
const MAX_BODY_BYTES = 320 * 1024;
const SHA256_RE = /^[0-9a-f]{64}$/i;
const OFFSET_RE = /(Z|[+-]\d{2}:\d{2})$/i;

function asTrimmedString(value: unknown, maxLength: number): string | undefined {
  if (typeof value !== "string") return undefined;
  const text = value.trim();
  if (!text) return undefined;
  return text.slice(0, maxLength);
}

function normalizeIdentity(raw: unknown): Record<string, unknown> | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const source = raw as Record<string, unknown>;
  const fileSha256 = asTrimmedString(source.file_sha256, 64)?.toLowerCase();
  const sessionStartedAt = asTrimmedString(source.session_started_at, 64);
  if (!fileSha256 || !SHA256_RE.test(fileSha256)) return null;
  if (!sessionStartedAt || !OFFSET_RE.test(sessionStartedAt) || Number.isNaN(Date.parse(sessionStartedAt))) return null;

  const identity: Record<string, unknown> = {
    ...source,
    file_sha256: fileSha256,
    session_started_at: sessionStartedAt,
  };
  for (const [key, max] of [
    ["provider", 80],
    ["serial_number", 200],
    ["external_device_id", 200],
    ["vehicle_profile", 200],
    ["vehicle", 200],
    ["logger_model", 200],
    ["machine_name", 200],
    ["file_name", 500],
  ] as const) {
    const value = asTrimmedString(source[key], max);
    if (value) identity[key] = value;
    else delete identity[key];
  }
  return identity;
}

export async function GET() {
  return NextResponse.json(
    {
      contract: "connected_bridge_official_ingest",
      version: CONTRACT_VERSION,
      authentication: { header: "x-bridge-key" },
      adapter: { header: "x-logger-adapter", default: DEFAULT_LOGGER_ADAPTER_ID, supported: listLoggerAdapters() },
      behavior: "Re-risolve atomicamente logger/vettura prima dell'Official Ingest. Nessuna Device Key richiesta al bridge Windows.",
      routing_required: true,
      date_metadata_required: true,
    },
    { headers: { "Cache-Control": "no-store" } },
  );
}

export async function POST(request: NextRequest) {
  const contentLength = Number(request.headers.get("content-length") || "0");
  if (contentLength > MAX_BODY_BYTES) {
    return NextResponse.json({ error: "Payload bridge troppo grande." }, { status: 413 });
  }

  const bridgeKey = request.headers.get("x-bridge-key")?.trim();
  if (!bridgeKey) return NextResponse.json({ error: "Header x-bridge-key mancante." }, { status: 401 });

  let raw: unknown;
  try { raw = await request.json(); }
  catch { return NextResponse.json({ error: "JSON non valido." }, { status: 400 }); }
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return NextResponse.json({ error: "Payload bridge non valido." }, { status: 400 });
  }
  const body = raw as Record<string, unknown>;

  const externalBatchId = asTrimmedString(body.external_batch_id, 200);
  if (!externalBatchId) return NextResponse.json({ error: "external_batch_id obbligatorio (max 200 caratteri)." }, { status: 400 });

  const identity = normalizeIdentity(body.identity);
  if (!identity) {
    return NextResponse.json({ error: "identity non valida: file_sha256 e session_started_at ISO con timezone sono obbligatori." }, { status: 400 });
  }

  if (!body.payload || typeof body.payload !== "object" || Array.isArray(body.payload)) {
    return NextResponse.json({ error: "payload obbligatorio." }, { status: 400 });
  }

  let payload: Record<string, unknown>;
  try {
    const adapterId = request.headers.get("x-logger-adapter")?.trim() || DEFAULT_LOGGER_ADAPTER_ID;
    payload = normalizeLoggerPayload(adapterId, "official_session", body.payload as Record<string, unknown>).payload;
  } catch (error) {
    return NextResponse.json({ error: error instanceof Error ? error.message : "Logger adapter non valido." }, { status: 400 });
  }

  if (typeof payload.started_at !== "string" || !payload.started_at.trim()) {
    return NextResponse.json({ error: "payload.started_at obbligatorio." }, { status: 400 });
  }
  if (typeof payload.ended_at !== "string" || !payload.ended_at.trim()) {
    return NextResponse.json({ error: "payload.ended_at obbligatorio." }, { status: 400 });
  }
  if (payload.laps !== undefined && !Array.isArray(payload.laps)) {
    return NextResponse.json({ error: "payload.laps deve essere un array." }, { status: 400 });
  }

  const metadata = (payload.metadata && typeof payload.metadata === "object" && !Array.isArray(payload.metadata))
    ? (payload.metadata as Record<string, unknown>)
    : {};
  const dateValidation = metadata.date_validation;
  const dateReady = dateValidation && typeof dateValidation === "object" && !Array.isArray(dateValidation)
    ? (dateValidation as Record<string, unknown>).official_ingest_ready === true &&
      (dateValidation as Record<string, unknown>).status === "validated"
    : false;
  if (!dateReady) {
    return NextResponse.json({ error: "Metadata data AiM non validato: Official Ingest bloccato." }, { status: 400 });
  }
  const productionPolicy = metadata.production_import_policy;
  const policyReady = productionPolicy && typeof productionPolicy === "object" && !Array.isArray(productionPolicy)
    ? (productionPolicy as Record<string, unknown>).id === "aim_track_session_strict_v1" &&
      (productionPolicy as Record<string, unknown>).status === "ready" &&
      (productionPolicy as Record<string, unknown>).automatic_official_ingest === true
    : false;
  if (!policyReady) {
    return NextResponse.json({ error: "Production Import Policy non pronta: Official Ingest bloccato." }, { status: 400 });
  }

  const identityStarted = Date.parse(String(identity.session_started_at));
  const payloadStarted = Date.parse(String(payload.started_at));
  if (!Number.isFinite(identityStarted) || !Number.isFinite(payloadStarted) || Math.abs(identityStarted - payloadStarted) > 2000) {
    return NextResponse.json({ error: "identity.session_started_at non coincide con payload.started_at." }, { status: 400 });
  }

  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const supabaseAnonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!supabaseUrl || !supabaseAnonKey) {
    return NextResponse.json({ error: "Configurazione server incompleta." }, { status: 500 });
  }

  const response = await fetch(`${supabaseUrl}/rest/v1/rpc/ingest_connected_session_from_bridge`, {
    method: "POST",
    headers: {
      apikey: supabaseAnonKey,
      Authorization: `Bearer ${supabaseAnonKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      p_bridge_key: bridgeKey,
      p_identity: identity,
      p_external_batch_id: externalBatchId,
      p_payload: payload,
    }),
    cache: "no-store",
  });

  const text = await response.text();
  let data: unknown = null;
  try { data = text ? JSON.parse(text) : null; }
  catch { data = { error: text || "Errore ingest bridge sconosciuto." }; }

  if (!response.ok) {
    const message = typeof data === "object" && data && "message" in data
      ? String((data as { message?: unknown }).message || "Ingest bridge rifiutato")
      : "Ingest bridge rifiutato";
    const dbCode = typeof data === "object" && data && "code" in data ? String(data.code) : "";
    let status = 400;
    let reasonCode = "unclassified_ingest_error";
    if (response.status >= 500 || response.status === 429 || /^(08|40|53|57)/.test(dbCode)) {
      status = 503;
      reasonCode = "server_temporarily_unavailable";
    } else if (/bridge key|credenziale bridge|bridge non/i.test(message)) {
      status = 401;
      reasonCode = "bridge_authorization_required";
    } else if (message.startsWith("Manual turn review:")) {
      status = 409;
      reasonCode = "manual_turn_review";
    } else if (message.startsWith("Historical hours review:")) {
      status = 409;
      reasonCode = "historical_hours_review";
    } else if (message.startsWith("Routing conflict:")) {
      status = 409;
      reasonCode = "duplicate_conflict";
    } else if (/routing|mapping|conflict|vettur|logger/i.test(message)) {
      status = 409;
      reasonCode = "routing_review";
    } else if (message === "Identità canonica AiM non valida") {
      reasonCode = "canonical_invalid";
    }
    return NextResponse.json({ error: message, reason_code: reasonCode, contract: "connected_bridge_official_ingest" }, { status });
  }

  // The journal wrapper commits known rejections as data, not SQL exceptions.
  if (data && typeof data === "object" && "import_rejected" in data && data.import_rejected === true) {
    const rejected = data as { reason_code?: unknown; error?: unknown };
    const reason = String(rejected.reason_code || "");
    const review = ["historical_hours_review", "duplicate_conflict", "routing_review", "manual_turn_review"].includes(reason);
    const blocked = ["canonical_invalid", "payload_invalid"].includes(reason);
    return NextResponse.json({ error: String(rejected.error || "Importazione rifiutata"), reason_code: reason, contract: "connected_bridge_official_ingest" }, { status: review ? 409 : blocked ? 400 : 503, headers: { "Cache-Control": "no-store" } });
  }
  return NextResponse.json(data, { status: 200, headers: { "Cache-Control": "no-store" } });
}
