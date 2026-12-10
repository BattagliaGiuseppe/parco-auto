"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { Copy, Download, KeyRound, Plus, RefreshCw, Save, ShieldCheck } from "lucide-react";
import { supabase } from "@/lib/supabaseClient";
import ImportHistory from "./ImportHistory";

type RoutingCar = { id: string; name: string; chassis_number?: string | null };
type RoutingDevice = {
  id: string;
  name: string;
  provider: string;
  model?: string | null;
  serial_number?: string | null;
  external_device_id?: string | null;
  routing_mode: "fixed_car" | "assignment_history";
  car_id: string;
  car_name: string;
  status: string;
};
type RoutingBridge = {
  id: string;
  name: string;
  provider: string;
  installation_id: string;
  machine_name?: string | null;
  status: "active" | "disabled" | "revoked";
  last_seen_at?: string | null;
  created_at: string;
  active_key_prefix?: string | null;
  enabled_device_ids: string[];
  pending_count: number;
};
type BridgeHealth = {
  id: string;
  status: RoutingBridge["status"];
  last_heartbeat_at: string | null;
  bridge_version: string | null;
  runtime_state: string | null;
  last_error_at: string | null;
  last_error_message: string | null;
  health_payload: Record<string, unknown> | null;
};
type BridgeHealthEvent = {
  id: string;
  bridge_id: string;
  event_type: string;
  occurred_at: string;
  recorded_at: string;
  detail: Record<string, unknown> | null;
};
const HEALTH_EVENT_LABELS: Record<string,string> = {
  heartbeat_first: "Heartbeat ricevuto",
  offline_inferred: "Offline (soglia heartbeat)",
  reconnected: "Comunicazione ripristinata",
  error_detected: "Anomalia rilevata",
  error_cleared: "Anomalia rientrata",
  version_changed: "Versione comunicata / aggiornata",
  disabled: "Bridge sospeso",
  enabled: "Bridge riabilitato",
  revoked: "Bridge revocato",
};
function diagnosticNumber(data: Record<string, unknown> | null | undefined, key: string): number | null {
  const value = data?.[key];
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value : null;
}
function diagnosticReport(bridge: RoutingBridge, health: BridgeHealth | undefined, events: BridgeHealthEvent[], now: number) {
  const data = health?.health_payload;
  const counts = Object.fromEntries(["discovered_files","waiting_files","uploaded_files","error_files","needs_mapping_files","conflict_files","routing_blocked_files","policy_blocked_files","watch_folders_total","watch_folders_available"].map(key=>[key,diagnosticNumber(data,key)]));
  const iso = (value: unknown) => typeof value === "string" && Number.isFinite(Date.parse(value)) ? new Date(value).toISOString() : null;
  const version = health?.bridge_version && /^p\d+(\.\d+)+$/.test(health.bridge_version) ? health.bridge_version : null;
  const state = health?.runtime_state;
  const report = {
    report_schema: "mm_bridge_diagnostic_v1",
    generated_at: new Date().toISOString(),
    administrative_status: bridge.status,
    connection_status: healthLabel(bridge,health,now).label,
    bridge_version: version,
    runtime_state: state && ["starting","running","scanning","processing","idle","error","stopped"].includes(state) ? state : null,
    last_heartbeat_at: iso(health?.last_heartbeat_at),
    last_scan_at: iso(data?.last_scan_at),
    last_success_at: iso(data?.last_success_at),
    last_error_at: iso(health?.last_error_at),
    current_error: Boolean(health?.last_error_message),
    counters: counts,
    aim_dll_present: typeof data?.aim_dll_present === "boolean" ? data.aim_dll_present : null,
    timing_provider: ["auto","aim_official_dll","aim_xrk"].includes(String(data?.timing_provider)) ? data?.timing_provider : null,
    recent_events: events.filter(e=>Object.prototype.hasOwnProperty.call(HEALTH_EVENT_LABELS,e.event_type)).map(e=>({type:e.event_type,occurred_at:iso(e.occurred_at),recorded_at:iso(e.recorded_at)})),
    limitations: "Snapshot, no credentials, paths, raw error messages or telemetry. DLL presence does not prove successful parsing. Offline intervals are inferred from heartbeat gaps and recorded after reconnect.",
  };
  const url = URL.createObjectURL(new Blob([JSON.stringify(report,null,2)],{type:"application/json"}));
  const a = document.createElement("a");
  a.href = url;
  a.download = "MM_Bridge_Diagnostic_" + new Date().toISOString().slice(0,10) + ".json";
  document.body.appendChild(a);
  a.click();
  a.remove();
  window.setTimeout(()=>URL.revokeObjectURL(url),1000);
}
function BridgeDiagnostics({bridge,health,events,historyReady,now}: {bridge:RoutingBridge;health?:BridgeHealth;events:BridgeHealthEvent[];historyReady:boolean;now:number}) {
  const data = health?.health_payload;
  const total = diagnosticNumber(data,"watch_folders_total");
  const available = diagnosticNumber(data,"watch_folders_available");
  const dll = typeof data?.aim_dll_present === "boolean" ? data.aim_dll_present : null;
  return <div className="mt-3 space-y-3">
    <div className="rounded-lg border border-neutral-200 p-3 text-xs dark:border-neutral-700">
      <div className="flex flex-wrap items-center justify-between gap-2"><b>Diagnostica locale</b>
        <button type="button" disabled={!health || !historyReady} onClick={()=>diagnosticReport(bridge,health,events,now)} className="inline-flex items-center gap-1 rounded-lg border border-neutral-300 px-2 py-1.5 font-bold disabled:opacity-40 dark:border-neutral-600"><Download size={13}/>Report JSON</button>
      </div>
      <div className="mt-2 grid gap-2 sm:grid-cols-2">
        <div>Cartelle accessibili: <b className={total!==null && (total===0 || (available!==null && available<total)) ? "text-amber-800 dark:text-amber-200" : ""}>{total===null || available===null ? "Non comunicato" : available+" / "+total}</b></div>
        <div>DLL AiM: <b className={dll===false ? "text-amber-800 dark:text-amber-200" : ""}>{dll===null ? "Non comunicato" : dll ? "File presenti" : "Non rilevata"}</b></div>
        <div>Provider configurato: <b>{typeof data?.timing_provider==="string" ? data.timing_provider : "—"}</b></div>
      </div>
      <p className="mt-2 text-neutral-500 dark:text-neutral-400">Ultimo controllo comunicato. La presenza dei file DLL non certifica la lettura delle sessioni. Il report esclude chiavi, percorsi locali, messaggi di errore completi e telemetria.</p>
    </div>
    <details className="rounded-lg border border-neutral-200 p-3 text-xs dark:border-neutral-700">
      <summary className="cursor-pointer font-bold">Storico operativo ({events.length})</summary>
      {!historyReady ? <p className="mt-2 text-neutral-500">Storico in attesa di aggiornamento.</p> : events.length===0 ? <p className="mt-2 text-neutral-500">Nessun evento registrato dopo l'attivazione dello storico.</p> : <div className="mt-2 max-h-60 space-y-2 overflow-auto">{events.map(event=><div key={event.id} className="flex flex-wrap items-start justify-between gap-2 border-b border-neutral-200 pb-2 dark:border-neutral-700"><div><b>{HEALTH_EVENT_LABELS[event.event_type] || "Evento operativo"}</b>{event.event_type==="offline_inferred" && <div className="text-neutral-500">Stimato al superamento della soglia di 90 secondi.</div>}</div><span className="text-neutral-500">{fmtDate(event.occurred_at)}</span></div>)}</div>}
      <p className="mt-2 text-neutral-500 dark:text-neutral-400">Ultimi eventi disponibili tra i 100 più recenti del team. Le interruzioni concluse sono registrate al successivo heartbeat, non all'istante esatto dello spegnimento.</p>
    </details>
  </div>;
}
type BridgeRelease = {
  version: string;
  filename: string;
  sha256: string;
  size_bytes: number;
  upgrade_from: string[];
};
const BRIDGE_DOWNLOAD = "/api/connected/bridge-release/download";
function validBridgeRelease(value: unknown): value is BridgeRelease {
  if (!value || typeof value !== "object") return false;
  const r = value as Partial<BridgeRelease>;
  return typeof r.version === "string" && /^p\d+(\.\d+)+$/.test(r.version)
    && typeof r.filename === "string" && /^MM_AiM_Bridge_P[\d.]+\.zip$/.test(r.filename)
    && typeof r.sha256 === "string" && /^[a-f0-9]{64}$/.test(r.sha256)
    && typeof r.size_bytes === "number" && Number.isSafeInteger(r.size_bytes) && r.size_bytes > 0
    && Array.isArray(r.upgrade_from) && r.upgrade_from.every(v => typeof v === "string");
}
function BridgeDistribution({release, failed}: {release: BridgeRelease | null; failed: boolean}) {
  return <section className="mb-4 rounded-xl border border-neutral-200 p-4 dark:border-neutral-700">
    <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
      <div>
        <div className="font-black">AiM Bridge per Windows</div>
        <div className="mt-1 text-xs text-neutral-500 dark:text-neutral-400">Installer dedicato · Windows x64 · nessun account GitHub richiesto</div>
        {release ? <div className="mt-2 text-sm font-bold">Versione {release.version.toUpperCase()} · {(release.size_bytes / 1024).toFixed(0)} KB</div> : <div className="mt-2 text-xs text-neutral-500">{failed ? "Pacchetto non verificato. Il controllo si ripeterà automaticamente." : "Verifica pacchetto in corso…"}</div>}
      </div>
      {release && <a href={BRIDGE_DOWNLOAD} download={release.filename} className="inline-flex items-center justify-center gap-2 rounded-xl bg-neutral-900 px-4 py-3 text-sm font-bold text-white dark:bg-white dark:text-neutral-950"><Download size={16}/>Scarica Bridge Windows</a>}
    </div>
    <div className="mt-4 grid gap-3 md:grid-cols-2">
      <div className="rounded-lg bg-neutral-50 p-3 text-xs dark:bg-neutral-900">
        <b>Prima installazione</b>
        <ol className="mt-2 list-decimal space-y-1 pl-4">
          <li>Crea un nuovo Bridge e autorizza i logger necessari.</li>
          <li>Scarica ed estrai tutto lo ZIP. Esegui <code>INSTALL_WINDOWS.bat</code>.</li>
          <li>Seleziona la cartella Race Studio, incolla la Bridge Key e verifica Online.</li>
        </ol>
        <p className="mt-2 text-neutral-500 dark:text-neutral-400">Il setup scarica Node e il provider ufficiale AiM. I file già presenti non vengono importati automaticamente.</p>
      </div>
      <div className="rounded-lg bg-neutral-50 p-3 text-xs dark:bg-neutral-900">
        <b>PC già configurato</b>
        <ol className="mt-2 list-decimal space-y-1 pl-4">
          <li>Scarica ed estrai tutto lo ZIP sul PC da aggiornare.</li>
          <li>Esegui <code>UPDATE_WINDOWS.bat</code>, non il primo installer.</li>
          <li>Dal menu Start avvia AiM Bridge e controlla la nuova versione.</li>
        </ol>
        <p className="mt-2 text-neutral-500 dark:text-neutral-400">Backup automatico; chiave, configurazione e baseline conservate. Nessun aggiornamento silenzioso.</p>
        {release && <p className="mt-2">Aggiornabile da: {release.upgrade_from.map(v=>v.toUpperCase()).join(", ")}.</p>}
      </div>
    </div>
    {release && <details className="mt-3 text-xs text-neutral-500 dark:text-neutral-400"><summary className="cursor-pointer">Integrità pacchetto · SHA-256</summary><code className="mt-2 block break-all">{release.sha256}</code><p className="mt-1">Verifica facoltativa con Get-FileHash in Windows. Il pacchetto non è firmato Authenticode: scaricalo solo dalla piattaforma ufficiale.</p></details>}
  </section>;
}
function healthLabel(bridge: RoutingBridge, health: BridgeHealth | undefined, now: number) {
  if (bridge.status !== "active") return { label: bridge.status === "revoked" ? "Revocato" : "Disabilitato", style: "bg-neutral-200 text-neutral-700 dark:bg-neutral-800 dark:text-neutral-200" };
  const last = health?.last_heartbeat_at ? Date.parse(health.last_heartbeat_at) : NaN;
  if (!Number.isFinite(last)) return { label: "Heartbeat non ricevuto", style: "bg-neutral-200 text-neutral-700 dark:bg-neutral-800 dark:text-neutral-200" };
  if (now - last > 90000 || health?.runtime_state === "stopped") return { label: "Offline", style: "bg-neutral-200 text-neutral-700 dark:bg-neutral-800 dark:text-neutral-200" };
  if (health?.runtime_state === "error" || health?.last_error_message || Number(health?.health_payload?.error_files || 0) > 0) return { label: "Online · errori", style: "bg-amber-100 text-amber-900 dark:bg-amber-950 dark:text-amber-200" };
  return { label: "Online", style: "bg-emerald-100 text-emerald-800 dark:bg-emerald-950 dark:text-emerald-200" };
}
function BridgeHealthCard({bridge, health, now, release}: {bridge: RoutingBridge; health?: BridgeHealth; now: number; release: BridgeRelease | null}) {
  const state = healthLabel(bridge, health, now);
  const counters = [["discovered_files", "Rilevati"], ["waiting_files", "In attesa"], ["uploaded_files", "Importati"], ["error_files", "Errori"], ["needs_mapping_files", "Da associare"], ["conflict_files", "Conflitti"], ["routing_blocked_files", "Routing bloccato"], ["policy_blocked_files", "Policy bloccata"]] as const;
  const data = health?.health_payload;
  const date = (key: string) => typeof data?.[key] === "string" && Number.isFinite(Date.parse(data[key] as string)) ? fmtDate(data[key] as string) : "—";
  return <div className="mt-3 rounded-lg bg-neutral-50 p-3 text-xs dark:bg-neutral-900">
    <div className="flex flex-wrap items-center justify-between gap-2"><span className={`rounded-full px-2 py-1 font-bold ${state.style}`}>{state.label}</span><span>Versione: {health?.bridge_version || "—"}</span></div>
    {release && bridge.status === "active" && <div className="mt-2">
      {health?.bridge_version === release.version ? <span className="font-semibold text-emerald-700 dark:text-emerald-300">Versione aggiornata (ultima comunicata)</span> :
        health?.bridge_version && release.upgrade_from.includes(health.bridge_version) ? <a href={BRIDGE_DOWNLOAD} download={release.filename} className="inline-flex items-center gap-1 font-bold text-amber-800 underline dark:text-amber-200"><Download size={13}/>Aggiornamento disponibile: {release.version.toUpperCase()}</a> :
        <span className="text-neutral-500 dark:text-neutral-400">{health?.bridge_version ? "Verifica manualmente la compatibilità della versione installata prima di aggiornare." : "Versione non comunicata: verifica AiM Bridge - Stato sul PC prima di aggiornare."}</span>}
    </div>}
    <div className="mt-2 text-neutral-600 dark:text-neutral-300">Heartbeat: {fmtDate(health?.last_heartbeat_at)} · Stato: {health?.runtime_state || "—"}</div>
    <div className="mt-1 text-neutral-600 dark:text-neutral-300">Scansione: {date("last_scan_at")} · Ultimo import: {date("last_success_at")}</div>
    <div className="mt-2 grid grid-cols-2 gap-2 sm:grid-cols-4">{counters.map(([key,label])=><div key={key} className="rounded border border-neutral-200 p-2 dark:border-neutral-700"><div className="text-neutral-500 dark:text-neutral-400">{label}</div><b className="text-sm">{typeof data?.[key] === "number" ? String(data[key]) : "—"}</b></div>)}</div>
    {health?.last_error_message && <div className="mt-2 break-all text-red-700 dark:text-red-300">Errore ({fmtDate(health.last_error_at)}): {health.last_error_message}</div>}
  </div>;
}
type RoutingObservation = {
  id: string;
  bridge_id: string;
  bridge_name: string;
  provider: string;
  file_sha256: string;
  session_started_at: string;
  identity: Record<string, unknown>;
  status: "resolved" | "needs_mapping" | "conflict" | "blocked";
  resolved_device_id?: string | null;
  resolved_device_name?: string | null;
  resolved_car_id?: string | null;
  resolved_car_name?: string | null;
  reason_code: string;
  message?: string | null;
  resolution_basis: string[];
  first_seen_at: string;
  last_seen_at: string;
  occurrences: number;
  resolved_at?: string | null;
};
type VehicleAlias = {
  id: string;
  provider: string;
  alias_type: string;
  alias_value: string;
  car_id: string;
  car_name: string;
  valid_from: string;
  valid_to?: string | null;
  source: string;
};
type DeviceAssignment = {
  id: string;
  device_id: string;
  device_name: string;
  car_id: string;
  car_name: string;
  valid_from: string;
  valid_to?: string | null;
  source: string;
};
type RoutingBundle = {
  bridges: RoutingBridge[];
  devices: RoutingDevice[];
  cars: RoutingCar[];
  observations: RoutingObservation[];
  aliases: VehicleAlias[];
  assignments: DeviceAssignment[];
  stats: { bridges: number; needs_mapping: number; conflicts: number; resolved: number };
};
type MappingDraft = { carId: string; deviceId: string; replaceConflicts: boolean; verified?: boolean };
type ImportFilter = "pending" | "needs_mapping" | "conflict" | "blocked" | "resolved" | "all";
type SecretState = { title: string; value: string } | null;

const emptyBundle: RoutingBundle = {
  bridges: [], devices: [], cars: [], observations: [], aliases: [], assignments: [],
  stats: { bridges: 0, needs_mapping: 0, conflicts: 0, resolved: 0 },
};

function fmtDate(value?: string | null) {
  if (!value || !Number.isFinite(Date.parse(value))) return "—";
  return new Intl.DateTimeFormat("it-IT", { dateStyle: "short", timeStyle: "short" }).format(new Date(value));
}
function identityText(identity: Record<string, unknown>, ...keys: string[]) {
  for (const key of keys) {
    const value = identity?.[key];
    if (typeof value === "string" && value.trim()) return value.trim();
  }
  return "";
}
function statusClass(status: RoutingObservation["status"]) {
  if (status === "resolved") return "bg-emerald-100 text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300";
  if (status === "conflict") return "bg-red-100 text-red-700 dark:bg-red-950 dark:text-red-300";
  if (status === "blocked") return "bg-neutral-200 text-neutral-700 dark:bg-neutral-800 dark:text-neutral-200";
  return "bg-amber-100 text-amber-800 dark:bg-amber-950 dark:text-amber-300";
}
function statusLabel(row: RoutingObservation) {
  if (row.reason_code === "mapping_configured_retry_required") return "Configurato · attesa bridge";
  if (row.status === "resolved") return "Routing risolto";
  if (row.status === "conflict") return "Conflitto";
  if (row.status === "blocked") return "Bloccato";
  return "Da associare";
}

export default function RoutingAdminPanel({ teamId, canEdit, canAuthorizeReconciliation=false }: { teamId: string; canEdit: boolean; canAuthorizeReconciliation?: boolean }) {
  const [bundle, setBundle] = useState<RoutingBundle>(emptyBundle);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [savingId, setSavingId] = useState<string | null>(null);
  const [showCreateBridge, setShowCreateBridge] = useState(false);
  const [bridgeForm, setBridgeForm] = useState({ name: "AiM Bridge", machineName: "", deviceIds: [] as string[] });
  const [bridgeSelections, setBridgeSelections] = useState<Record<string, string[]>>({});
  const [mappingDrafts, setMappingDrafts] = useState<Record<string, MappingDraft>>({});
  const [importFilter, setImportFilter] = useState<ImportFilter>("pending");
  const [importSearch, setImportSearch] = useState("");
  const [secret, setSecret] = useState<SecretState>(null);
  const [healthSnapshot, setHealthSnapshot] = useState<{teamId: string; rows: Record<string, BridgeHealth>; refreshedAt: number}>({teamId: "", rows: {}, refreshedAt: 0});
  const [healthError, setHealthError] = useState<string | null>(null);
  const [healthNow, setHealthNow] = useState(Date.now);
  const [historySnapshot,setHistorySnapshot] = useState<{teamId:string;rows:BridgeHealthEvent[]}>({teamId:"",rows:[]});
  const [historyError,setHistoryError] = useState<string|null>(null);
  const [statusSaving,setStatusSaving] = useState<string|null>(null);
  const [healthRefresh,setHealthRefresh] = useState(0);
  const [release, setRelease] = useState<BridgeRelease | null>(null);
  const [releaseFailed, setReleaseFailed] = useState(false);
  useEffect(() => {
    let cancelled = false;
    let active: AbortController | null = null;
    const refreshRelease = async () => {
      if (active) return;
      const controller = new AbortController();
      active = controller;
      const timeout = window.setTimeout(() => controller.abort(), 10000);
      try {
        const response = await fetch("/api/connected/bridge-release", { cache: "no-store", signal: controller.signal });
        if (!response.ok) throw new Error("Release non disponibile");
        const data: unknown = await response.json();
        if (!validBridgeRelease(data)) throw new Error("Release non valida");
        if (!cancelled) { setRelease(data); setReleaseFailed(false); }
      } catch {
        if (!cancelled) { setRelease(null); setReleaseFailed(true); }
      } finally { window.clearTimeout(timeout); active = null; }
    };
    void refreshRelease();
    const timer = window.setInterval(() => { void refreshRelease(); }, 60000);
    return () => { cancelled = true; active?.abort(); window.clearInterval(timer); };
  }, []);
  useEffect(() => {
    if (!teamId) return;
    let cancelled = false;
    let busy = false;
    setHealthError(null);
    setHistoryError(null);
    const refresh = async () => {
      if (busy) return;
      busy = true;
      try {
        const [healthR,historyR] = await Promise.all([
          supabase.from("connected_bridges")
            .select("id,status,last_heartbeat_at,bridge_version,runtime_state,last_error_at,last_error_message,health_payload")
            .eq("team_id",teamId),
          supabase.from("connected_bridge_health_events")
            .select("id,bridge_id,event_type,occurred_at,recorded_at,detail")
            .eq("team_id",teamId).order("occurred_at",{ascending:false}).limit(100),
        ]);
        if (cancelled) return;
        if (healthR.error) setHealthError("Monitoraggio non aggiornato: "+healthR.error.message);
        else {
          setHealthSnapshot({teamId, rows:Object.fromEntries(((healthR.data || []) as BridgeHealth[]).map(row=>[row.id,row])),refreshedAt:Date.now()});
          setHealthError(null);
        }
        if (historyR.error) setHistoryError("Storico non aggiornato: "+historyR.error.message);
        else { setHistorySnapshot({teamId,rows:(historyR.data || []) as BridgeHealthEvent[]}); setHistoryError(null); }
      } catch {
        if (!cancelled) { setHealthError("Connessione al monitoraggio non disponibile."); setHistoryError("Connessione allo storico non disponibile."); }
      } finally { busy = false; }
    };
    void refresh();
    const timer = window.setInterval(() => { setHealthNow(Date.now()); void refresh(); }, 10000);
    return () => { cancelled = true; window.clearInterval(timer); };
  }, [teamId,healthRefresh]);

  const load = useCallback(async () => {
    if (!teamId) return;
    setLoading(true); setError(null);
    const [bridgesR, bridgeDevicesR, devicesR, carsR, observationsR, aliasesR, assignmentsR] = await Promise.all([
      supabase.from("connected_bridges").select("id,name,provider,installation_id,machine_name,status,last_seen_at,created_at,metadata").eq("team_id", teamId).order("created_at", { ascending: false }),
      supabase.from("connected_bridge_devices").select("bridge_id,device_id,enabled").eq("team_id", teamId),
      supabase.from("connected_devices").select("id,name,provider,model,serial_number,external_device_id,routing_mode,car_id,status").eq("team_id", teamId).order("name"),
      supabase.from("cars").select("id,name,chassis_number").eq("team_id", teamId).order("name"),
      supabase.from("connected_routing_observations").select("id,bridge_id,provider,file_sha256,session_started_at,identity,status,resolved_device_id,resolved_car_id,reason_code,message,resolution_basis,first_seen_at,last_seen_at,occurrences,resolved_at").eq("team_id", teamId).order("last_seen_at", { ascending: false }).limit(100),
      supabase.from("connected_vehicle_aliases").select("id,provider,alias_type,alias_value,car_id,valid_from,valid_to,source").eq("team_id", teamId).order("valid_from", { ascending: false }).limit(100),
      supabase.from("connected_device_car_assignments").select("id,device_id,car_id,valid_from,valid_to,source").eq("team_id", teamId).order("valid_from", { ascending: false }).limit(100),
    ]);
    const firstError = [bridgesR.error, bridgeDevicesR.error, devicesR.error, carsR.error, observationsR.error, aliasesR.error, assignmentsR.error].find(Boolean);
    if (firstError) { setError(firstError.message); setLoading(false); return; }

    const cars = (carsR.data || []) as RoutingCar[];
    const carNames = new Map(cars.map((c) => [c.id, c.name]));
    const devices = ((devicesR.data || []) as Array<Omit<RoutingDevice, "car_name">>).map((d) => ({ ...d, car_name: carNames.get(d.car_id) || "—" }));
    const deviceNames = new Map(devices.map((d) => [d.id, d.name]));
    const enabledByBridge = new Map<string, string[]>();
    for (const row of bridgeDevicesR.data || []) {
      if (!row.enabled) continue;
      enabledByBridge.set(row.bridge_id, [...(enabledByBridge.get(row.bridge_id) || []), row.device_id]);
    }
    const rawObservations = (observationsR.data || []) as Array<Omit<RoutingObservation, "bridge_name" | "resolved_device_name" | "resolved_car_name">>;
    const pendingByBridge = new Map<string, number>();
    for (const o of rawObservations) if (o.status !== "resolved") pendingByBridge.set(o.bridge_id, (pendingByBridge.get(o.bridge_id) || 0) + 1);
    const bridgeNames = new Map((bridgesR.data || []).map((b) => [b.id, b.name]));
    const observations: RoutingObservation[] = rawObservations.map((o) => ({
      ...o,
      bridge_name: bridgeNames.get(o.bridge_id) || "AiM Bridge",
      resolved_device_name: o.resolved_device_id ? deviceNames.get(o.resolved_device_id) || null : null,
      resolved_car_name: o.resolved_car_id ? carNames.get(o.resolved_car_id) || null : null,
    }));
    observations.sort((a,b) => {
      const p = (x: RoutingObservation) => x.status === "conflict" ? 0 : x.status === "needs_mapping" ? 1 : x.status === "blocked" ? 2 : 3;
      return p(a) - p(b) || new Date(b.last_seen_at).getTime() - new Date(a.last_seen_at).getTime();
    });
    const bridges: RoutingBridge[] = (bridgesR.data || []).map((b) => ({
      id: b.id, name: b.name, provider: b.provider, installation_id: b.installation_id, machine_name: b.machine_name, status: b.status,
      last_seen_at: b.last_seen_at, created_at: b.created_at,
      active_key_prefix: typeof b.metadata === "object" && b.metadata && "active_key_prefix" in b.metadata ? String((b.metadata as Record<string, unknown>).active_key_prefix || "") : null,
      enabled_device_ids: enabledByBridge.get(b.id) || [], pending_count: pendingByBridge.get(b.id) || 0,
    }));
    const aliases: VehicleAlias[] = (aliasesR.data || []).map((a) => ({ ...a, car_name: carNames.get(a.car_id) || "—" }));
    const assignments: DeviceAssignment[] = (assignmentsR.data || []).map((a) => ({ ...a, device_name: deviceNames.get(a.device_id) || "—", car_name: carNames.get(a.car_id) || "—" }));
    const next: RoutingBundle = {
      bridges, devices, cars, observations, aliases, assignments,
      stats: {
        bridges: bridges.filter((b) => b.status === "active").length,
        needs_mapping: observations.filter((o) => o.status === "needs_mapping").length,
        conflicts: observations.filter((o) => o.status === "conflict").length,
        resolved: observations.filter((o) => o.status === "resolved").length,
      },
    };
    setBundle(next);
    setBridgeSelections(Object.fromEntries(bridges.map((b) => [b.id, b.enabled_device_ids || []])));
    setMappingDrafts((current) => {
      const copy = { ...current };
      for (const o of observations) {
        if (!copy[o.id]) {
          const bridge = bridges.find((b) => b.id === o.bridge_id);
          const onlyDevice = bridge?.enabled_device_ids?.length === 1 ? bridge.enabled_device_ids[0] : "";
          copy[o.id] = { carId: o.resolved_car_id || "", deviceId: o.resolved_device_id || onlyDevice || "", replaceConflicts: false, verified: false };
        }
      }
      return copy;
    });
    setLoading(false);
  }, [teamId]);

  useEffect(() => { void load(); }, [load]);

  const queue = useMemo(() => {
    const term = importSearch.trim().toLocaleLowerCase();
    return bundle.observations.filter(o => {
      if (importFilter === "pending" && o.status === "resolved") return false;
      if (importFilter !== "pending" && importFilter !== "all" && o.status !== importFilter) return false;
      if (!term) return true;
      return [identityText(o.identity,"vehicle_profile","vehicle"),identityText(o.identity,"serial_number","external_device_id"),identityText(o.identity,"file_name"),o.file_sha256,o.reason_code,o.bridge_name,o.resolved_car_name,o.resolved_device_name].some(v=>String(v||"").toLocaleLowerCase().includes(term));
    });
  }, [bundle.observations,importFilter,importSearch]);
  const blockedCount = bundle.observations.filter(o=>o.status==="blocked").length;
  const recentResolved = useMemo(
    () => bundle.observations.filter((o) => o.status === "resolved").slice(0, 10),
    [bundle.observations]
  );
  const currentAliases = useMemo(() => bundle.aliases.filter((a) => !a.valid_to), [bundle.aliases]);
  const currentAssignments = useMemo(() => bundle.assignments.filter((a) => !a.valid_to), [bundle.assignments]);

  const liveBridges = useMemo(()=>bundle.bridges.map(b=>{
    const row = healthSnapshot.teamId===teamId ? healthSnapshot.rows[b.id] : undefined;
    return row ? {...b,status:row.status} : b;
  }),[bundle.bridges,healthSnapshot,teamId]);

  async function toggleBridgeStatus(bridge: RoutingBridge) {
    if (!canEdit || statusSaving || bridge.status==="revoked") return;
    const target = bridge.status==="active" ? "disabled" : "active";
    const prompt = target==="disabled" ? "Sospendere "+bridge.name+"? Le nuove richieste saranno bloccate. Non si arresta il PC e un'importazione già in corso potrebbe completarsi." : "Riabilitare "+bridge.name+" con la stessa Bridge Key?";
    if (!confirm(prompt)) return;
    setStatusSaving(bridge.id);
    setError(null);
    try {
      const {error:rpcError} = await supabase.rpc("set_connected_bridge_status",{p_team_id:teamId,p_bridge_id:bridge.id,p_status:target});
      if (rpcError) { setError(rpcError.message); return; }
      setBundle(prev=>({...prev,bridges:prev.bridges.map(b=>b.id===bridge.id ? {...b,status:target}:b)}));
      setHealthSnapshot(prev=>{
        if (prev.teamId!==teamId || !prev.rows[bridge.id]) return prev;
        const row = prev.rows[bridge.id];
        return {...prev,rows:{...prev.rows,[bridge.id]:{...row,status:target,...(target==="active" ? {last_heartbeat_at:null,runtime_state:null,last_error_message:null,health_payload:{}} : {})}}};
      });
      setHealthRefresh(v=>v+1);
    } catch { setError("Impossibile aggiornare lo stato del Bridge."); }
    finally { setStatusSaving(null); }
  }

  async function createBridge() {
    if (!canEdit || !bridgeForm.name.trim()) return;
    setSavingId("create-bridge"); setError(null);
    const { data, error: rpcError } = await supabase.rpc("create_connected_bridge", {
      p_team_id: teamId,
      p_name: bridgeForm.name.trim(),
      p_machine_name: bridgeForm.machineName.trim() || null,
      p_device_ids: bridgeForm.deviceIds,
    });
    setSavingId(null);
    if (rpcError) { setError(rpcError.message); return; }
    const result = data as { bridge_key?: string };
    setSecret({ title: "Bridge Key creata", value: result.bridge_key || "" });
    setShowCreateBridge(false);
    setBridgeForm({ name: "AiM Bridge", machineName: "", deviceIds: [] });
    await load();
  }

  async function rotateBridgeKey(bridge: RoutingBridge) {
    if (!canEdit || !confirm(`Ruotare la Bridge Key di ${bridge.name}? La chiave precedente smetterà di funzionare.`)) return;
    setSavingId(`key-${bridge.id}`); setError(null);
    const { data, error: rpcError } = await supabase.rpc("rotate_connected_bridge_key", {
      p_team_id: teamId, p_bridge_id: bridge.id,
    });
    setSavingId(null);
    if (rpcError) { setError(rpcError.message); return; }
    const result = data as { bridge_key?: string };
    setSecret({ title: "Nuova Bridge Key", value: result.bridge_key || "" });
    await load();
  }

  async function saveBridgeDevices(bridge: RoutingBridge) {
    if (!canEdit) return;
    setSavingId(`bridge-${bridge.id}`); setError(null);
    const { error: rpcError } = await supabase.rpc("set_connected_bridge_devices", {
      p_team_id: teamId,
      p_bridge_id: bridge.id,
      p_device_ids: bridgeSelections[bridge.id] || [],
    });
    setSavingId(null);
    if (rpcError) setError(rpcError.message); else await load();
  }

  async function saveMapping(observation: RoutingObservation) {
    if (!canEdit || !["needs_mapping","conflict"].includes(observation.status) || error || savingId) return;
    const draft = mappingDrafts[observation.id] || { carId: "", deviceId: "", replaceConflicts: false };
    if (!draft.carId || !draft.deviceId || !draft.verified) {
      setError("Seleziona vettura e logger, poi conferma la verifica dei dati.");
      return;
    }
    const selectedCar = bundle.cars.find(c=>c.id===draft.carId);
    const selectedDevice = bundle.devices.find(d=>d.id===draft.deviceId && d.status==="active");
    if (!selectedCar || !selectedDevice) { setError("Vettura o logger non disponibili nel team."); return; }
    if (!confirm(`Confermare associazione a ${selectedCar.name} (telaio: ${selectedCar.chassis_number || "non registrato"}) con logger ${selectedDevice.name} dalla data della sessione ${fmtDate(observation.session_started_at)}? ${draft.replaceConflicts?"ATTENZIONE: è richiesta la correzione di associazioni preesistenti.":""} Il file non viene ancora importato.`)) return;
    setSavingId(`mapping-${observation.id}`); setError(null);
    const { error: rpcError } = await supabase.rpc("apply_connected_routing_mapping", {
      p_team_id: teamId,
      p_observation_id: observation.id,
      p_car_id: draft.carId,
      p_device_id: draft.deviceId,
      p_replace_conflicts: draft.replaceConflicts,
    });
    setSavingId(null);
    if (rpcError) setError(rpcError.message); else { setMappingDrafts(current=>({...current,[observation.id]:{...draft,verified:false,replaceConflicts:false}})); await load(); }
  }

  if (loading) {
    return <section className="rounded-2xl border border-neutral-200 bg-white p-5 text-sm text-neutral-500 shadow-sm dark:border-neutral-800 dark:bg-neutral-950">Caricamento routing multi-auto...</section>;
  }

  return <>
    <section className="rounded-2xl border border-neutral-200 bg-white text-neutral-900 shadow-sm dark:border-neutral-800 dark:bg-neutral-950 dark:text-neutral-100">
      <div className="flex flex-col gap-3 border-b border-neutral-200 px-4 py-4 dark:border-neutral-800 md:flex-row md:items-center md:justify-between">
        <div>
          <div className="flex items-center gap-2 font-black"><ShieldCheck size={18}/>Routing AiM multi-auto</div>
          <div className="mt-1 text-xs text-neutral-500">Un solo bridge Windows può gestire più logger e più vetture. Nessun XRK viene importato finché logger, Vehicle e vettura non sono coerenti.</div>
        </div>
        <div className="flex gap-2">
          <button onClick={() => void load()} className="inline-flex items-center gap-2 rounded-xl border border-neutral-300 bg-white px-3 py-2 text-xs font-bold text-neutral-900 hover:bg-neutral-50 dark:border-neutral-700 dark:bg-neutral-900 dark:text-neutral-100 dark:hover:bg-neutral-800"><RefreshCw size={14}/>Aggiorna</button>
          {canEdit && <button onClick={() => setShowCreateBridge(true)} className="inline-flex items-center gap-2 rounded-xl bg-neutral-900 px-3 py-2 text-xs font-bold text-white dark:bg-white dark:text-neutral-950"><Plus size={14}/>Nuovo bridge</button>}
        </div>
      </div>

      {error && <div className="m-4 rounded-xl border border-red-300 bg-red-50 p-3 text-sm text-red-800 dark:border-red-900 dark:bg-red-950 dark:text-red-200">{error}</div>}

      <div className="grid gap-3 p-4 sm:grid-cols-4">
        <div className="rounded-xl border border-neutral-200 p-3 dark:border-neutral-800"><div className="text-xs font-bold uppercase text-neutral-500">Bridge attivi</div><div className="mt-1 text-2xl font-black">{liveBridges.filter(b=>b.status==="active").length}</div></div>
        <div className="rounded-xl border border-neutral-200 p-3 dark:border-neutral-800"><div className="text-xs font-bold uppercase text-neutral-500">Da associare</div><div className="mt-1 text-2xl font-black text-amber-700 dark:text-amber-300">{bundle.stats.needs_mapping}</div></div>
        <div className="rounded-xl border border-neutral-200 p-3 dark:border-neutral-800"><div className="text-xs font-bold uppercase text-neutral-500">Conflitti</div><div className="mt-1 text-2xl font-black text-red-700 dark:text-red-300">{bundle.stats.conflicts}</div></div>
        <div className="rounded-xl border border-neutral-200 p-3 dark:border-neutral-800"><div className="text-xs font-bold uppercase text-neutral-500">Risolti</div><div className="mt-1 text-2xl font-black text-emerald-700 dark:text-emerald-300">{bundle.stats.resolved}</div></div>
      </div>

      <div className="border-t border-neutral-200 p-4 dark:border-neutral-800">
        <div className="mb-1 font-black">Bridge Windows</div>
        <div className="mb-3 text-xs text-neutral-500">Heartbeat ogni 30 secondi · Offline dopo 90 secondi · Monitoraggio aggiornato ogni 10 secondi</div>
        <BridgeDistribution release={release} failed={releaseFailed}/>
        {healthError && <p className="mb-3 text-xs text-amber-700 dark:text-amber-300">{healthError} — eventuali dati visualizzati sono quelli dell'ultimo aggiornamento riuscito.</p>}
        {historyError && <p className="mb-3 text-xs text-amber-800 dark:text-amber-200">{historyError}</p>}
        <div className="mb-3 grid grid-cols-2 gap-2 sm:grid-cols-4">
          {[["Registrati",liveBridges.length],["Online",liveBridges.filter(b=>healthLabel(b,healthSnapshot.teamId===teamId?healthSnapshot.rows[b.id]:undefined,healthNow).label.startsWith("Online")).length],["Offline",liveBridges.filter(b=>healthLabel(b,healthSnapshot.teamId===teamId?healthSnapshot.rows[b.id]:undefined,healthNow).label==="Offline").length],["Sospesi / revocati",liveBridges.filter(b=>b.status!=="active").length]].map(([label,count])=><div key={label} className="rounded-lg border border-neutral-200 p-2 text-xs dark:border-neutral-800"><div className="text-neutral-500">{label}</div><b className="text-lg">{count}</b></div>)}
        </div>
        {liveBridges.length === 0 ? <div className="rounded-xl border border-dashed border-neutral-300 p-4 text-sm text-neutral-500 dark:border-neutral-700">Nessun bridge registrato. Crea un nuovo Bridge per associare il PC e generare la sua chiave personale.</div> : <div className="grid gap-3 xl:grid-cols-2">
          {liveBridges.map((bridge) => <div key={bridge.id} className="rounded-xl border border-neutral-200 p-4 dark:border-neutral-800">
            <div className="flex items-start justify-between gap-3">
              <div><div className="font-black">{bridge.name}</div><div className="mt-1 text-xs text-neutral-500">{bridge.machine_name || "PC non ancora identificato"} · key {bridge.active_key_prefix || "—"}</div><div className="mt-1 text-xs text-neutral-500">Ultimo contatto: {fmtDate(bridge.last_seen_at)} · Coda: {bridge.pending_count}</div></div>
              {canEdit && <div className="flex shrink-0 flex-col gap-2">
                {bridge.status!=="revoked" && <button type="button" disabled={statusSaving!==null || Boolean(healthError) || healthSnapshot.teamId!==teamId || !healthSnapshot.rows[bridge.id]} onClick={()=>void toggleBridgeStatus(bridge)} className="rounded-lg border border-neutral-300 px-2 py-1.5 text-xs font-bold disabled:opacity-40 dark:border-neutral-700">{statusSaving===bridge.id ? "Attendere…" : bridge.status==="active" ? "Sospendi" : "Riabilita"}</button>}
                <button disabled={savingId===`key-${bridge.id}` || bridge.status==="revoked"} onClick={() => void rotateBridgeKey(bridge)} className="inline-flex items-center gap-1 rounded-lg border border-neutral-300 px-2 py-1.5 text-xs font-bold disabled:opacity-40 dark:border-neutral-700"><KeyRound size={13}/>Ruota key</button>
              </div>}
            </div>
            <div className="mt-3 border-t border-neutral-200 pt-3 dark:border-neutral-800">
              <BridgeHealthCard bridge={bridge} health={healthSnapshot.teamId === teamId ? healthSnapshot.rows[bridge.id] : undefined} now={healthNow} release={release}/>
              <BridgeDiagnostics bridge={bridge} health={healthSnapshot.teamId===teamId?healthSnapshot.rows[bridge.id]:undefined} events={historySnapshot.teamId===teamId?historySnapshot.rows.filter(e=>e.bridge_id===bridge.id):[]} historyReady={historySnapshot.teamId===teamId && !historyError} now={healthNow}/>
              <div className="mb-2 mt-3 text-xs font-bold uppercase text-neutral-500">Logger autorizzati</div>
              <div className="grid gap-2 sm:grid-cols-2">
                {bundle.devices.filter((d) => d.status === "active").map((d) => {
                  const selected = (bridgeSelections[bridge.id] || []).includes(d.id);
                  return <label key={d.id} className="flex items-start gap-2 rounded-lg border border-neutral-200 p-2 text-xs dark:border-neutral-800">
                    <input type="checkbox" disabled={!canEdit} checked={selected} onChange={(e) => setBridgeSelections((all) => ({ ...all, [bridge.id]: e.target.checked ? [...new Set([...(all[bridge.id] || []), d.id])] : (all[bridge.id] || []).filter((id) => id !== d.id) }))}/>
                    <span><b>{d.name}</b><span className="block text-neutral-500">{d.car_name}{d.serial_number ? ` · ${d.serial_number}` : ""}</span></span>
                  </label>;
                })}
              </div>
              {canEdit && <div className="mt-3 flex justify-end"><button disabled={savingId===`bridge-${bridge.id}`} onClick={() => void saveBridgeDevices(bridge)} className="inline-flex items-center gap-2 rounded-lg bg-neutral-900 px-3 py-2 text-xs font-bold text-white disabled:opacity-50 dark:bg-white dark:text-neutral-950"><Save size={13}/>{savingId===`bridge-${bridge.id}`?"Salvataggio...":"Salva logger"}</button></div>}
            </div>
          </div>)}
        </div>}
      </div>

      <div className="border-t border-neutral-200 p-4 dark:border-neutral-800">
        <div id="import-center" className="scroll-mt-6">
          <h2 className="text-lg font-black">Centro importazioni AiM</h2>
          <p className="mt-1 text-xs text-neutral-500">Ultime {bundle.observations.length} osservazioni di routing (massimo 100). XRK e XRZ possono avere osservazioni distinte. Questi contatori non sono il numero di sessioni ufficiali importate.</p>
          <div className="my-3 grid grid-cols-2 gap-2 sm:grid-cols-4">
            {([["needs_mapping","Da associare",bundle.stats.needs_mapping],["conflict","Conflitti",bundle.stats.conflicts],["blocked","Bloccati",blockedCount],["resolved","Routing risolto",bundle.stats.resolved]] as const).map(([value,label,count])=><button type="button" key={value} aria-pressed={importFilter===value} onClick={()=>setImportFilter(value)} className={`rounded-lg border p-3 text-left text-xs dark:border-neutral-700 ${importFilter===value?"border-neutral-900 bg-neutral-100 dark:bg-neutral-800":"border-neutral-200"}`}><span className="block text-neutral-500">{label}</span><b className="text-xl">{count}</b></button>)}
          </div>
          <div className="mb-3 flex flex-wrap gap-2">
            <label className="flex-1 text-xs font-semibold">Cerca file, Vehicle, logger o motivo<input value={importSearch} onChange={e=>setImportSearch(e.target.value)} className="mt-1 block w-full rounded-lg border border-neutral-300 bg-transparent p-2 text-sm dark:border-neutral-700" placeholder="Es. G1-17-0011"/></label>
            <label className="text-xs font-semibold">Stato<select value={importFilter} onChange={e=>setImportFilter(e.target.value as ImportFilter)} className="mt-1 block rounded-lg border border-neutral-300 bg-white p-2 text-sm dark:border-neutral-700 dark:bg-neutral-900"><option value="pending">Da gestire</option><option value="needs_mapping">Da associare</option><option value="conflict">Conflitti</option><option value="blocked">Bloccati</option><option value="resolved">Routing risolto</option><option value="all">Tutti</option></select></label>
          </div>
          <div className="mb-3 text-xs text-neutral-500">Il mapping salva l'associazione ma non importa il file. Il Bridge deve rieseguire il resolver e la politica di importazione. Verifica le sessioni effettivamente ricevute nella sezione Sessioni automatiche recenti. Le anomalie successive al routing non sono ancora tutte registrate in questa coda.</div>
        </div>
        {queue.length === 0 ? <div className="rounded-xl border border-neutral-200 p-4 text-sm text-neutral-500 dark:border-neutral-700">{error?"Dati non aggiornati. Riprova il caricamento.":"Nessuna osservazione corrispondente ai filtri."}</div> : <div className="space-y-3">
          {queue.map((o) => {
            const vehicle = identityText(o.identity,"vehicle_profile","vehicle") || "—";
            const serial = identityText(o.identity,"serial_number","external_device_id") || "—";
            const fileName = identityText(o.identity,"file_name") || `${o.file_sha256.slice(0,12)}…`;
            const draft = mappingDrafts[o.id] || { carId: "", deviceId: "", replaceConflicts: false };
            const bridge = bundle.bridges.find((b) => b.id === o.bridge_id);
            const allowed = new Set(bridge?.enabled_device_ids || []);
            const deviceOptions = bundle.devices.filter((d) => d.status === "active");
            const selectedCar = bundle.cars.find(c=>c.id===draft.carId);
            const chassisMismatch = Boolean(selectedCar && vehicle !== "—" && selectedCar.chassis_number && selectedCar.chassis_number.trim().toUpperCase()!==vehicle.trim().toUpperCase());
            return <div key={o.id} className="rounded-xl border border-neutral-200 p-4 dark:border-neutral-800">
              <div className="flex flex-col gap-2 md:flex-row md:items-start md:justify-between">
                <div className="min-w-0"><div className="flex flex-wrap items-center gap-2"><span className={`rounded-full px-2 py-1 text-xs font-bold ${statusClass(o.status)}`}>{statusLabel(o)}</span><span className="text-xs font-semibold">{o.bridge_name}</span></div><div className="mt-2 truncate text-sm font-bold" title={fileName}>{fileName}</div><div className="mt-1 text-xs text-neutral-500">Sessione: {fmtDate(o.session_started_at)} · rilevato {o.occurrences}×</div></div>
                <div className="text-xs text-neutral-500 md:text-right"><div>Vehicle: <b className="text-neutral-800 dark:text-neutral-200">{vehicle}</b></div><div>Seriale/ID: <b className="text-neutral-800 dark:text-neutral-200">{serial}</b></div></div>
              </div>
              <div className="mt-3 rounded-lg bg-neutral-50 p-3 text-xs text-neutral-600 dark:bg-neutral-900 dark:text-neutral-300"><b>{o.reason_code}</b> · {o.message || "Verifica richiesta"}</div>
              {o.status==="resolved" && <p className="mt-2 text-xs text-neutral-500">Routing coerente: non equivale a importazione confermata.</p>}
              {o.status==="blocked" && <p className="mt-2 text-xs text-neutral-500">Verificare il motivo del blocco. Nessuna associazione forzata da questa schermata.</p>}
              {canEdit && ["needs_mapping","conflict"].includes(o.status) && <div className="mt-3 grid gap-3 md:grid-cols-[1fr_1fr_auto] md:items-end">
                <label className="text-xs font-bold text-neutral-600 dark:text-neutral-300">Vettura<select value={draft.carId} onChange={(e) => setMappingDrafts((all) => ({...all,[o.id]:{...draft,carId:e.target.value,verified:false}}))} className="mt-1 w-full rounded-lg border border-neutral-300 bg-white px-3 py-2 text-sm text-neutral-900 dark:border-neutral-700 dark:bg-neutral-900 dark:text-neutral-100"><option value="">Seleziona vettura</option>{bundle.cars.map((c)=><option key={c.id} value={c.id}>{c.name}{c.chassis_number?` · ${c.chassis_number}`:" · telaio non registrato"}</option>)}</select></label>
                <label className="text-xs font-bold text-neutral-600 dark:text-neutral-300">Logger<select value={draft.deviceId} onChange={(e) => setMappingDrafts((all) => ({...all,[o.id]:{...draft,deviceId:e.target.value,verified:false}}))} className="mt-1 w-full rounded-lg border border-neutral-300 bg-white px-3 py-2 text-sm text-neutral-900 dark:border-neutral-700 dark:bg-neutral-900 dark:text-neutral-100"><option value="">Seleziona logger</option>{deviceOptions.map((d)=><option key={d.id} value={d.id}>{d.name} · {d.car_name}{allowed.has(d.id)?"":" · verrà autorizzato"}</option>)}</select></label>
                <button disabled={Boolean(savingId) || Boolean(error) || !draft.carId || !draft.deviceId || !draft.verified} onClick={() => void saveMapping(o)} className="inline-flex items-center justify-center gap-2 rounded-lg bg-neutral-900 px-3 py-2.5 text-xs font-bold text-white disabled:opacity-40 dark:bg-white dark:text-neutral-950"><Save size={13}/>{savingId===`mapping-${o.id}`?"Salvataggio...":"Salva mapping"}</button>
                {chassisMismatch && <p className="md:col-span-3 rounded-lg bg-amber-50 p-3 text-xs text-amber-900 dark:bg-amber-950 dark:text-amber-200">Il profilo Vehicle non coincide con il numero di telaio della vettura selezionata. Potrebbe essere un alias legittimo: verifica con i dati reali prima di confermare.</p>}
                <label className="md:col-span-3 flex items-start gap-2 text-xs text-neutral-500"><input type="checkbox" checked={draft.replaceConflicts} onChange={(e) => setMappingDrafts((all) => ({...all,[o.id]:{...draft,replaceConflicts:e.target.checked,verified:false}}))}/><span><b>Conferma correzione/spostamento</b>: abilita solo se stai correggendo un seriale già associato o spostando il logger da un'altra vettura a partire dalla data della sessione.</span></label>
                <label className="md:col-span-3 flex items-start gap-2 text-xs font-semibold"><input type="checkbox" checked={Boolean(draft.verified)} onChange={e=>setMappingDrafts(all=>({...all,[o.id]:{...draft,verified:e.target.checked}}))}/><span>Ho verificato il profilo Vehicle, il telaio, il logger e la data della sessione. Confermo l'associazione a partire da {fmtDate(o.session_started_at)}.</span></label>
              </div>}
            </div>;
          })}
        </div>}
      </div>

      <div className="border-t border-neutral-200 px-4 pb-4 dark:border-neutral-800"><ImportHistory key={teamId} teamId={teamId} cars={bundle.cars} canAuthorizeReconciliation={canAuthorizeReconciliation}/></div>
      <div className="grid border-t border-neutral-200 dark:border-neutral-800 lg:grid-cols-2">
        <div className="p-4 lg:border-r lg:border-neutral-200 lg:dark:border-neutral-800"><div className="mb-3 font-black">Vehicle Race Studio attivi</div>{currentAliases.length===0?<div className="text-sm text-neutral-500">Nessun alias Vehicle configurato.</div>:<div className="space-y-2">{currentAliases.map((a)=><div key={a.id} className="flex items-center justify-between gap-3 rounded-lg border border-neutral-200 p-2 text-sm dark:border-neutral-800"><span><b>{a.alias_value}</b><span className="block text-xs text-neutral-500">{a.provider} · dal {fmtDate(a.valid_from)}</span></span><span className="font-bold">{a.car_name}</span></div>)}</div>}</div>
        <div className="p-4"><div className="mb-3 font-black">Assegnazioni logger correnti</div>{currentAssignments.length===0?<div className="text-sm text-neutral-500">Nessun logger in modalità storico assegnazioni.</div>:<div className="space-y-2">{currentAssignments.map((a)=><div key={a.id} className="flex items-center justify-between gap-3 rounded-lg border border-neutral-200 p-2 text-sm dark:border-neutral-800"><span><b>{a.device_name}</b><span className="block text-xs text-neutral-500">dal {fmtDate(a.valid_from)}</span></span><span className="font-bold">{a.car_name}</span></div>)}</div>}</div>
      </div>

      {recentResolved.length > 0 && <div className="border-t border-neutral-200 p-4 dark:border-neutral-800"><div className="mb-2 text-xs font-bold uppercase text-neutral-500">Ultimi routing risolti (non conferma importazione)</div><div className="flex flex-wrap gap-2">{recentResolved.map((o)=><span key={o.id} className="rounded-full bg-emerald-50 px-3 py-1.5 text-xs font-semibold text-emerald-700 dark:bg-emerald-950 dark:text-emerald-300">{identityText(o.identity,"vehicle_profile","vehicle") || o.resolved_device_name || "XRK"} → {o.resolved_car_name || "vettura"}</span>)}</div></div>}
    </section>

    {showCreateBridge && <div className="fixed inset-0 z-[95] flex items-center justify-center bg-black/70 p-4"><div className="w-full max-w-2xl rounded-3xl border border-neutral-200 bg-white p-6 text-neutral-900 shadow-2xl dark:border-neutral-800 dark:bg-neutral-950 dark:text-neutral-100"><h2 className="text-xl font-black">Registra AiM Bridge</h2><p className="mt-1 text-sm text-neutral-500">La Bridge Key identifica questa installazione Windows; i logger autorizzati possono essere modificati anche in seguito.</p><div className="mt-4 grid gap-3 sm:grid-cols-2"><label className="text-sm font-semibold">Nome bridge<input value={bridgeForm.name} onChange={(e)=>setBridgeForm({...bridgeForm,name:e.target.value})} className="mt-1 w-full rounded-xl border border-neutral-300 bg-white px-3 py-2.5 text-neutral-900 placeholder:text-neutral-400 focus:border-neutral-500 focus:outline-none dark:border-neutral-700 dark:bg-neutral-900 dark:text-neutral-100 dark:placeholder:text-neutral-500" placeholder="PC Race Studio box"/></label><label className="text-sm font-semibold">Nome PC (opzionale)<input value={bridgeForm.machineName} onChange={(e)=>setBridgeForm({...bridgeForm,machineName:e.target.value})} className="mt-1 w-full rounded-xl border border-neutral-300 bg-white px-3 py-2.5 text-neutral-900 placeholder:text-neutral-400 focus:border-neutral-500 focus:outline-none dark:border-neutral-700 dark:bg-neutral-900 dark:text-neutral-100 dark:placeholder:text-neutral-500" placeholder="RACE-PC-01"/></label></div><div className="mt-4"><div className="mb-2 text-sm font-bold">Logger autorizzati</div><div className="grid max-h-60 gap-2 overflow-auto sm:grid-cols-2">{bundle.devices.filter((d)=>d.status==='active').map((d)=>{const checked=bridgeForm.deviceIds.includes(d.id);return <label key={d.id} className="flex items-start gap-2 rounded-xl border border-neutral-200 p-3 text-sm dark:border-neutral-800"><input type="checkbox" checked={checked} onChange={(e)=>setBridgeForm({...bridgeForm,deviceIds:e.target.checked?[...new Set([...bridgeForm.deviceIds,d.id])]:bridgeForm.deviceIds.filter((id)=>id!==d.id)})}/><span><b>{d.name}</b><span className="block text-xs text-neutral-500">{d.car_name}{d.serial_number?` · ${d.serial_number}`:""}</span></span></label>})}</div></div><div className="mt-5 flex justify-end gap-2"><button onClick={()=>setShowCreateBridge(false)} className="rounded-xl border border-neutral-300 px-4 py-2 font-semibold dark:border-neutral-700">Annulla</button><button disabled={savingId==='create-bridge'||!bridgeForm.name.trim()} onClick={()=>void createBridge()} className="rounded-xl bg-neutral-900 px-4 py-2 font-bold text-white disabled:opacity-40 dark:bg-white dark:text-neutral-950">{savingId==='create-bridge'?"Creazione...":"Crea e genera Bridge Key"}</button></div></div></div>}

    {secret && <div className="fixed inset-0 z-[100] flex items-center justify-center bg-black/75 p-4"><div className="w-full max-w-2xl rounded-3xl border border-neutral-200 bg-white p-6 text-neutral-900 shadow-2xl dark:border-neutral-800 dark:bg-neutral-950 dark:text-neutral-100"><h2 className="text-xl font-black">{secret.title}</h2><div className="mt-3 rounded-xl border border-amber-300 bg-amber-50 p-3 text-sm text-amber-900 dark:border-amber-900 dark:bg-amber-950 dark:text-amber-200">Salva questa Bridge Key adesso. Viene mostrata una sola volta e nel database resta soltanto l'hash.</div><div className="mt-4 flex gap-2"><code className="min-w-0 flex-1 break-all rounded-xl bg-neutral-950 p-3 text-sm text-white">{secret.value}</code><button onClick={()=>void navigator.clipboard.writeText(secret.value)} className="rounded-xl border border-neutral-300 bg-white px-3 dark:border-neutral-700 dark:bg-neutral-900"><Copy size={18}/></button></div><div className="mt-5 flex justify-end"><button onClick={()=>setSecret(null)} className="rounded-xl bg-neutral-900 px-4 py-2 font-bold text-white dark:bg-white dark:text-neutral-950">Ho salvato la chiave</button></div></div></div>}
  </>;
}
