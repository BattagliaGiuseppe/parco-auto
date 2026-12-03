import { accessSync, constants, existsSync, readFileSync, writeFileSync, statSync, readdirSync, mkdirSync, renameSync } from "node:fs";
import { basename, dirname, extname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseAimIsolated } from "./lib/aim-parse-worker.mjs";
import { classifyImportOutcome } from "./lib/import-outcome.mjs";
import { officialAimDllAvailable } from "./lib/aim-official-dll-provider.mjs";
import { AIM_PRODUCTION_POLICY_ID, attachAimProductionImportPolicy } from "./lib/production-import-policy.mjs";

const BRIDGE_VERSION = "p2.9.5.3.4";
const __dirname = dirname(fileURLToPath(import.meta.url));
const processStartedAt = new Date().toISOString();

function argValue(name) {
  const i = process.argv.indexOf(name);
  return i >= 0 ? process.argv[i + 1] : null;
}
const once = process.argv.includes("--once");
const dryRun = process.argv.includes("--dry-run");
const explicitFile = argValue("--file");
const configPath = resolve(argValue("--config") || join(__dirname, "config.json"));

if (!existsSync(configPath)) {
  console.error(`Config non trovato: ${configPath}`);
  console.error("Copia config.example.json in config.json e configura watchFolders/Bridge Key.");
  process.exit(2);
}

function readJsonFile(filePath) {
  const raw = readFileSync(filePath, "utf8").replace(/^\uFEFF/, "");
  return JSON.parse(raw);
}

const config = readJsonFile(configPath);
const apiBaseUrl = String(config.apiBaseUrl || "https://motorsportmanagement.vercel.app").replace(/\/$/, "");
const bridgeKey = process.env[String(config.bridgeKeyEnv || "MM_BRIDGE_KEY")] || config.bridgeKey;
if (!bridgeKey || String(bridgeKey).length < 20) {
  console.error(`Bridge Key mancante. Imposta ${config.bridgeKeyEnv || "MM_BRIDGE_KEY"} oppure bridgeKey nel config.`);
  process.exit(2);
}
const machineName = String(config.machineName || process.env.COMPUTERNAME || process.env.HOSTNAME || "unknown").trim().slice(0, 200);

const stableMs = Math.max(5000, Number(config.stableSeconds || 15) * 1000);
const scanIntervalMs = Math.max(2000, Number(config.scanIntervalSeconds || 5) * 1000);
const recursive = config.recursive !== false;
const ignoreExistingOnFirstRun = config.ignoreExistingOnFirstRun !== false;
const retryBaseMs = Math.max(30, Number(config.retryBaseSeconds || 60)) * 1000;
const retryMaxMs = Math.max(retryBaseMs, Number(config.retryMaxSeconds || 3600) * 1000);
const routingRetryMs = Math.max(15, Number(config.routingRetrySeconds || 60)) * 1000;
const heartbeatSeconds = Number(config.heartbeatSeconds ?? 30);
const heartbeatMs = (Number.isFinite(heartbeatSeconds) ? Math.min(30, Math.max(15, heartbeatSeconds)) : 30) * 1000;
const allowUnvalidatedTimingProvider = config.allowUnvalidatedTimingProvider === true;
const timingProvider = String(config.timingProvider || "auto");
const productionImportPolicy = String(config.productionImportPolicy || AIM_PRODUCTION_POLICY_ID);
if (productionImportPolicy !== AIM_PRODUCTION_POLICY_ID) {
  console.error(`Production Import Policy non supportata: ${productionImportPolicy}. Attesa: ${AIM_PRODUCTION_POLICY_ID}`);
  process.exit(2);
}
const aimDllPath = String(config.aimDllPath || process.env.MM_AIM_DLL_PATH || "");
const statePath = resolve(isAbsolute(config.stateFile || "") ? config.stateFile : join(__dirname, config.stateFile || ".mm-aim-bridge-state.json"));
const statusPath = resolve(isAbsolute(config.statusFile || "") ? config.statusFile : join(__dirname, config.statusFile || ".mm-aim-bridge-status.json"));

function ensureParent(filePath) {
  mkdirSync(dirname(filePath), { recursive: true });
}

function writeJsonAtomic(filePath, value) {
  ensureParent(filePath);
  const tmp = `${filePath}.${process.pid}.tmp`;
  writeFileSync(tmp, JSON.stringify(value, null, 2));
  renameSync(tmp, filePath);
}

function loadState() {
  try {
    const parsed = readJsonFile(statePath);
    return { version: 3, initializedAt: null, files: {}, ...parsed, files: parsed?.files || {} };
  } catch {
    return { version: 3, initializedAt: null, files: {} };
  }
}
function saveState(state) {
  writeJsonAtomic(statePath, state);
}

let bridgeStatus = {
  bridgeVersion: BRIDGE_VERSION,
  pid: process.pid,
  processStartedAt,
  mode: dryRun ? "dry_run" : once || explicitFile ? "one_shot" : "watch",
  state: "starting",
  apiBaseUrl,
  timingProvider,
  productionImportPolicy,
  lastScanAt: null,
  lastSuccessAt: null,
  lastErrorAt: null,
  lastError: null,
  lastFile: null,
  discoveredFiles: 0,
  waitingFiles: 0,
  baselineIgnoredFiles: 0,
  uploadedFiles: 0,
  errorFiles: 0,
  needsMappingFiles: 0,
  conflictFiles: 0,
  routingBlockedFiles: 0,
  policyBlockedFiles: 0,
  lastHeartbeatAt: null,
  lastHeartbeatErrorAt: null,
  lastHeartbeatError: null,
};

function updateStatus(patch = {}) {
  bridgeStatus = { ...bridgeStatus, ...patch, updatedAt: new Date().toISOString() };
  try { writeJsonAtomic(statusPath, bridgeStatus); }
  catch (error) { console.error(`Status file non scrivibile: ${error instanceof Error ? error.message : error}`); }
}

function localDiagnostics() {
  const folders = Array.isArray(config.watchFolders) ? config.watchFolders : [];
  let available = 0;
  for (const folder of folders) {
    try {
      if (typeof folder !== "string" || !folder.trim()) continue;
      const path = resolve(folder);
      if (!statSync(path).isDirectory()) continue;
      accessSync(path, constants.R_OK);
      available++;
    } catch {}
  }
  let dllPresent = false;
  try { dllPresent = officialAimDllAvailable(aimDllPath); } catch {}
  return { watchFoldersTotal: folders.length, watchFoldersAvailable: available, aimDllPresent: dllPresent };
}

function heartbeatPayload() {
  const diagnostics = localDiagnostics();
  updateStatus(diagnostics);
  return {
    watch_folders_total: diagnostics.watchFoldersTotal,
    watch_folders_available: diagnostics.watchFoldersAvailable,
    aim_dll_present: diagnostics.aimDllPresent,
    timing_provider: timingProvider,
    bridge_version: BRIDGE_VERSION,
    machine_name: machineName,
    state: bridgeStatus.state,
    mode: bridgeStatus.mode,
    pid: process.pid,
    process_started_at: processStartedAt,
    last_scan_at: bridgeStatus.lastScanAt,
    last_success_at: bridgeStatus.lastSuccessAt,
    last_error_at: bridgeStatus.lastErrorAt,
    last_error: bridgeStatus.lastError,
    discovered_files: bridgeStatus.discoveredFiles,
    waiting_files: bridgeStatus.waitingFiles,
    uploaded_files: bridgeStatus.uploadedFiles,
    error_files: bridgeStatus.errorFiles,
    needs_mapping_files: bridgeStatus.needsMappingFiles,
    conflict_files: bridgeStatus.conflictFiles,
    routing_blocked_files: bridgeStatus.routingBlockedFiles,
    policy_blocked_files: bridgeStatus.policyBlockedFiles,
  };
}

let heartbeatBusy = false;
async function sendHeartbeat() {
  if (dryRun || heartbeatBusy) return;
  heartbeatBusy = true;
  try {
    const result = await postJson(
      "/api/connected/bridge-heartbeat",
      { "x-bridge-key": String(bridgeKey) },
      heartbeatPayload(),
      AbortSignal.timeout(12000),
    );
    if (!result.response.ok || result.data?.ok !== true) {
      throw new Error(`Heartbeat ${result.response.status}: ${JSON.stringify(result.data)}`);
    }
    updateStatus({
      lastHeartbeatAt: new Date().toISOString(),
      lastHeartbeatErrorAt: null,
      lastHeartbeatError: null,
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    updateStatus({
      lastHeartbeatErrorAt: new Date().toISOString(),
      lastHeartbeatError: message,
    });
    console.error(`Heartbeat server non riuscito: ${message}`);
  } finally { heartbeatBusy = false; }
}

function listAimFiles(folder) {
  const out = [];
  if (!existsSync(folder)) return out;
  for (const entry of readdirSync(folder, { withFileTypes: true })) {
    const full = join(folder, entry.name);
    if (entry.isDirectory() && recursive) out.push(...listAimFiles(full));
    else if (entry.isFile() && [".xrk", ".xrz"].includes(extname(entry.name).toLowerCase())) out.push(full);
  }
  return out;
}

function fileSignature(filePath) {
  const st = statSync(filePath);
  return { stat: st, signature: `${st.size}:${st.mtimeMs}` };
}

function retryDelayMs(attempt) {
  const exp = Math.max(0, Math.min(16, Number(attempt || 1) - 1));
  return Math.min(retryMaxMs, retryBaseMs * (2 ** exp));
}

function markError(filePath, state, error) {
  const previous = state.files[filePath] || {};
  let signature = previous.signature;
  try { signature = fileSignature(filePath).signature; } catch {}
  const attempts = Number(previous.errorAttempts || 0) + 1;
  const delay = retryDelayMs(attempts);
  const message = error instanceof Error ? error.message : String(error);
  state.files[filePath] = {
    ...previous,
    signature,
    status: "error",
    errorAttempts: attempts,
    errorMessage: message,
    lastAttemptAt: new Date().toISOString(),
    nextRetryAt: new Date(Date.now() + delay).toISOString(),
  };
  updateStatus({
    state: "error",
    lastErrorAt: new Date().toISOString(),
    lastError: message,
    lastFile: filePath,
  });
}

function initializeBaselineIfNeeded(state, files) {
  if (explicitFile || dryRun || !ignoreExistingOnFirstRun || state.initializedAt) return false;
  const now = Date.now();
  const nowIso = new Date(now).toISOString();
  let baselineCount = 0;
  for (const file of files) {
    try {
      const { signature } = fileSignature(file);
      state.files[file] = {
        signature,
        stableSince: now,
        status: "baseline_ignored",
        baselineAt: nowIso,
      };
      baselineCount += 1;
    } catch {}
  }
  state.version = 3;
  state.initializedAt = nowIso;
  state.baselineCount = baselineCount;
  saveState(state);
  console.log(`[${nowIso}] Baseline iniziale creata: ${baselineCount} file AiM esistenti ignorati.`);
  console.log("Da questo momento verranno importati automaticamente solo file nuovi o modificati.");
  updateStatus({ state: "idle", baselineIgnoredFiles: baselineCount, discoveredFiles: files.length, lastScanAt: nowIso });
  return true;
}

function buildRoutingIdentity(parsed, hash, filePath) {
  const metadata = parsed?.payload?.metadata || {};
  const dateValidation = metadata.date_validation || {};
  const identity = {
    provider: "aim_race_studio",
    file_sha256: hash,
    session_started_at: parsed.payload.started_at,
    machine_name: machineName,
    file_name: basename(filePath),
    metadata: {
      date_validation: dateValidation,
      driver: metadata.driver || null,
      track: metadata.venue || parsed.payload.track_name || null,
    },
  };
  if (metadata.logger_serial) identity.serial_number = String(metadata.logger_serial);
  if (metadata.logger_external_device_id) identity.external_device_id = String(metadata.logger_external_device_id);
  if (metadata.vehicle) {
    identity.vehicle_profile = String(metadata.vehicle);
    identity.vehicle = String(metadata.vehicle);
  }
  if (metadata.logger_model) identity.logger_model = String(metadata.logger_model);
  return identity;
}

async function postJson(path, headers, body, signal = AbortSignal.timeout(60000)) {
  const response = await fetch(`${apiBaseUrl}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
    signal,
  });
  const text = await response.text();
  let data;
  try { data = text ? JSON.parse(text) : null; }
  catch { data = { raw: text }; }
  return { response, data };
}

function markStaticBlocked(filePath, state, { signature, hash, status, reason, detail, productionPolicy = null }) {
  state.files[filePath] = {
    ...(state.files[filePath] || {}),
    signature,
    hash,
    status,
    blockedReason: reason,
    blockedDetail: detail,
    productionPolicy,
    blockedAt: new Date().toISOString(),
    errorAttempts: 0,
    errorMessage: null,
    nextRetryAt: null,
    nextRoutingRetryAt: null,
  };
  updateStatus({ state: "idle", lastFile: filePath, lastError: null });
  return { status, reason };
}

function markRoutingDecision(filePath, state, { signature, hash, route, identity }) {
  const routingStatus = `routing_${route?.status || "blocked"}`;
  state.files[filePath] = {
    ...(state.files[filePath] || {}),
    signature,
    hash,
    status: routingStatus,
    route,
    routingIdentity: identity,
    routingCheckedAt: new Date().toISOString(),
    nextRoutingRetryAt: new Date(Date.now() + routingRetryMs).toISOString(),
    errorAttempts: 0,
    errorMessage: null,
    nextRetryAt: null,
  };
  updateStatus({ state: "idle", lastFile: filePath, lastError: null });
  return { status: routingStatus, route };
}

async function upload(filePath, state) {
  const { stat: fileStat, signature } = fileSignature(filePath);
  const now = Date.now();
  const previous = state.files[filePath] || {};

  if (!explicitFile) {
    if (["metadata_blocked", "policy_blocked"].includes(previous.status) && previous.signature === signature) {
      return { status: "skip", reason: previous.status };
    }
    if (String(previous.status || "").startsWith("routing_") && previous.signature === signature && previous.nextRoutingRetryAt) {
      const nextRoutingRetry = Date.parse(previous.nextRoutingRetryAt);
      if (Number.isFinite(nextRoutingRetry) && nextRoutingRetry > now) {
        return { status: "routing_wait", reason: previous.status, nextRoutingRetryAt: previous.nextRoutingRetryAt };
      }
    }

    if (previous.status === "baseline_ignored" && previous.signature === signature) {
      return { status: "skip", reason: "baseline_ignored" };
    }

    if (previous.signature !== signature) {
      state.files[filePath] = {
        signature,
        stableSince: now,
        status: "waiting_stable",
        errorAttempts: 0,
        errorMessage: null,
        nextRetryAt: null,
      };
      return { status: "waiting", reason: "file_changed" };
    }
    if (!previous.stableSince || now - previous.stableSince < stableMs) return { status: "waiting", reason: "stabilizing" };
    if (previous.status === "uploaded" && previous.signature === signature) return { status: "skip", reason: "already_uploaded" };
    if (previous.status === "error" && previous.nextRetryAt) {
      const nextRetry = Date.parse(previous.nextRetryAt);
      if (Number.isFinite(nextRetry) && nextRetry > now) return { status: "retry_wait", reason: "backoff", nextRetryAt: previous.nextRetryAt };
    }
  }

  console.log(`\n[${new Date().toISOString()}] AiM session: ${filePath}`);
  updateStatus({ state: "processing", lastFile: filePath, lastError: null });
  console.log("  Lettura AiM isolata: avvio worker (timeout 180s)");
  const { parsed, hash, canonicalXrkSha256 } = await parseAimIsolated(filePath, {
    fileStat, timingProvider, aimDllPath, watchFolders: config.watchFolders || [],
  });
  if (fileSignature(filePath).signature !== signature) {
    throw new Error("File AiM modificato durante l'elaborazione; nuovo tentativo dopo stabilizzazione.");
  }
  console.log(`  Lettura AiM completata: hash XRK canonico=${canonicalXrkSha256 || "non disponibile"}`);
  if (previous.hash === hash && previous.status === "uploaded") {
    updateStatus({ state: "idle" });
    return { status: "skip", reason: "same_hash" };
  }
  if (!dryRun && !canonicalXrkSha256) {
    throw new Error("Hash XRK canonico non disponibile: importazione XRZ sospesa per sicurezza.");
  }
  const externalBatchId = `aim-xrk:${canonicalXrkSha256 || hash}`;
  const audited = attachAimProductionImportPolicy({
    ...parsed.payload,
    metadata: {
      ...(parsed.payload?.metadata || {}),
      source_file_sha256: hash,
      canonical_xrk_sha256: canonicalXrkSha256,
      source_file_size_bytes: fileStat.size,
      bridge_version: BRIDGE_VERSION,
    },
  });
  parsed.payload = audited.payload;
  const productionPolicy = audited.decision;
  const lapNormalization = parsed.payload?.metadata?.lap_normalization || null;
  console.log(`  giri cronometrati=${parsed.payload.laps_count} track=${parsed.payload.track_seconds}s engine=${parsed.payload.engine_seconds ?? "n/d"}s`);
  if (lapNormalization) {
    console.log(`  lap normalization=${lapNormalization.method} confidence=${lapNormalization.confidence} raw=${lapNormalization.raw_segments} timed=${lapNormalization.timed_laps}`);
    if (lapNormalization.out_lap) console.log(`  OUT=${lapNormalization.out_lap.duration_seconds}s`);
    if (lapNormalization.in_lap) console.log(`  IN=${lapNormalization.in_lap.duration_seconds}s`);
  }
  console.log(`  maxSpeed=${parsed.payload.max_speed ?? "n/d"} km/h maxRPM=${parsed.payload.max_rpm ?? "n/d"}`);
  console.log(`  production policy=${productionPolicy.id} status=${productionPolicy.status}`);
  if (productionPolicy.warnings.length) console.log(`  warnings=${productionPolicy.warnings.join(",")}`);
  if (productionPolicy.blocking_reasons.length) console.log(`  BLOCK=${productionPolicy.blocking_reasons.join(",")}`);

  if (dryRun) {
    console.log(JSON.stringify({ external_batch_id: externalBatchId, production_import_policy: productionPolicy, payload: parsed.payload }, null, 2));
    updateStatus({ state: "idle", lastFile: filePath });
    return { status: "dry_run", productionPolicy };
  }

  const dateValidation = parsed.payload?.metadata?.date_validation || null;
  if (!dateValidation || dateValidation.official_ingest_ready !== true) {
    console.log(`  METADATA BLOCK: data=${dateValidation?.status || "missing"} format=${dateValidation?.format || "n/d"}`);
    return markStaticBlocked(filePath, state, {
      signature, hash, status: "metadata_blocked",
      reason: "session_date_metadata_not_safe",
      detail: dateValidation,
      productionPolicy,
    });
  }

  if (productionPolicy.automatic_official_ingest !== true) {
    console.log(`  POLICY BLOCK: ${productionPolicy.blocking_reasons.join(",") || "unknown_reason"}`);
    return markStaticBlocked(filePath, state, {
      signature, hash, status: "policy_blocked",
      reason: productionPolicy.blocking_reasons.join(",") || "unknown_reason",
      detail: productionPolicy,
      productionPolicy,
    });
  }

  if (lapNormalization && lapNormalization.confidence !== "high") {
    return markStaticBlocked(filePath, state, {
      signature, hash, status: "policy_blocked",
      reason: "lap_normalization_not_high_confidence",
      detail: lapNormalization,
      productionPolicy,
    });
  }

  const timingValidation = parsed.payload?.metadata?.timing_validation || null;
  if (timingValidation && timingValidation.official_ingest_ready !== true && !allowUnvalidatedTimingProvider) {
    return markStaticBlocked(filePath, state, {
      signature, hash, status: "policy_blocked",
      reason: "timing_provider_not_validated",
      detail: timingValidation,
      productionPolicy,
    });
  }

  const identity = buildRoutingIdentity(parsed, hash, filePath);
  console.log("  Routing server: avvio");
  const resolved = await postJson(
    "/api/connected/bridge-resolve",
    { "x-bridge-key": String(bridgeKey) },
    { identity },
  );
  if (!resolved.response.ok) {
    const authHint = [401, 403].includes(resolved.response.status) ? " Verifica la Bridge Key e lo stato del bridge." : "";
    throw new Error(`Bridge Resolver ${resolved.response.status}: ${JSON.stringify(resolved.data)}.${authHint}`);
  }
  const route = resolved.data || {};
  console.log(`  routing=${route.status || "unknown"} reason=${route.reason_code || "n/d"} device=${route.resolved_device_name || "n/d"} car=${route.resolved_car_name || "n/d"}`);
  if (route.status !== "resolved" || route.safe_to_ingest !== true) {
    return markRoutingDecision(filePath, state, { signature, hash, route, identity });
  }

  console.log("  Official Ingest: avvio");
  const ingested = await postJson(
    "/api/connected/bridge-ingest",
    {
      "x-bridge-key": String(bridgeKey),
      "x-logger-adapter": "aim_race_studio_v1",
    },
    { external_batch_id: externalBatchId, identity, payload: parsed.payload },
  );
  const result = ingested.data;
  const outcome = classifyImportOutcome(ingested.response.status, result);
  if (outcome.kind === "review") {
    const pending = markRoutingDecision(filePath, state, {
      signature, hash, identity,
      route: { ...route, status: "conflict", safe_to_ingest: false,
        reason_code: outcome.reason, message: String(result?.error || outcome.reason).slice(0, 500) },
    });
    state.files[filePath].canonicalXrkSha256 = canonicalXrkSha256;
    state.files[filePath].nextRoutingRetryAt = new Date(Date.now() + Math.max(routingRetryMs, 300000)).toISOString();
    return pending;
  }
  if (outcome.kind === "blocked") {
    return markStaticBlocked(filePath, state, { signature, hash, status: "policy_blocked",
      reason: outcome.reason, detail: String(result?.error || outcome.reason).slice(0, 500), productionPolicy });
  }
  if (outcome.kind !== "uploaded") {
    throw new Error(`Bridge Official Ingest ${ingested.response.status}: ${outcome.reason}`);
  }

  state.files[filePath] = {
    signature,
    stableSince: previous.stableSince || now,
    hash,
    status: "uploaded",
    canonicalXrkSha256,
    externalBatchId,
    uploadedAt: new Date().toISOString(),
    errorAttempts: 0,
    errorMessage: null,
    nextRetryAt: null,
    result,
    route,
    routingIdentity: identity,
  };
  console.log(`  OK session_id=${result?.session_id || "?"} duplicate=${Boolean(result?.duplicate)} hours=${result?.hours_applied ?? "?"}`);
  updateStatus({
    state: "idle",
    lastSuccessAt: new Date().toISOString(),
    lastFile: filePath,
    lastError: null,
  });
  return { status: "uploaded", result };
}

function summarizeState(state) {
  const values = Object.values(state.files || {});
  return {
    baselineIgnoredFiles: values.filter((x) => x?.status === "baseline_ignored").length,
    uploadedFiles: values.filter((x) => x?.status === "uploaded").length,
    waitingFiles: values.filter((x) => x?.status === "waiting_stable").length,
    errorFiles: values.filter((x) => x?.status === "error").length,
    needsMappingFiles: values.filter((x) => x?.status === "routing_needs_mapping").length,
    conflictFiles: values.filter((x) => x?.status === "routing_conflict").length,
    routingBlockedFiles: values.filter((x) => x?.status === "routing_blocked").length,
    policyBlockedFiles: values.filter((x) => ["metadata_blocked", "policy_blocked"].includes(x?.status)).length,
  };
}

async function scan() {
  const state = loadState();
  const files = explicitFile
    ? [resolve(explicitFile)]
    : (config.watchFolders || []).flatMap((folder) => listAimFiles(resolve(folder)));
  files.sort((a, b) => statSync(a).mtimeMs - statSync(b).mtimeMs);

  const scanAt = new Date().toISOString();
  updateStatus({ state: "scanning", lastScanAt: scanAt, discoveredFiles: files.length });

  if (initializeBaselineIfNeeded(state, files)) return;

  for (const file of files) {
    try {
      const result = await upload(file, state);
      if (result?.status === "retry_wait") {
        const p = state.files[file];
        if (p?.nextRetryAt) console.log(`  Attesa retry ${file} fino a ${p.nextRetryAt}`);
      }
    } catch (error) {
      markError(file, state, error);
      console.error(`  ERRORE ${file}: ${error instanceof Error ? error.message : error}`);
    } finally {
      saveState(state);
    }
  }
  if (!files.length) console.log(`[${scanAt}] Nessun file AiM trovato.`);
  updateStatus({ state: bridgeStatus.state === "error" ? "error" : "idle", ...summarizeState(state), lastScanAt: scanAt, discoveredFiles: files.length });
}

console.log(`Motorsport Management AiM Session Bridge ${BRIDGE_VERSION}`);
console.log(`API: ${apiBaseUrl}`);
console.log(`Modalita: ${dryRun ? "DRY RUN" : once || explicitFile ? "ONE SHOT" : "WATCH"}`);
console.log(`Timing provider: ${timingProvider}`);
console.log(`Production Import Policy: ${productionImportPolicy}`);
console.log(`Routing: MULTI-CAR SERVER RESOLVER (machine=${machineName})`);
console.log(`State: ${statePath}`);
console.log(`Status: ${statusPath}`);
console.log(`Baseline iniziale: ${ignoreExistingOnFirstRun ? "IGNORA FILE ESISTENTI" : "DISABILITATA"}`);

updateStatus({ state: "running" });

process.on("SIGINT", () => {
  updateStatus({ state: "stopped", stoppedAt: new Date().toISOString() });
  process.exit(0);
});
process.on("SIGTERM", () => {
  updateStatus({ state: "stopped", stoppedAt: new Date().toISOString() });
  process.exit(0);
});

let scanBusy = false;
async function safeScan() {
  if (scanBusy) return;
  scanBusy = true;
  try { await scan(); }
  catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.error(message);
    updateStatus({ state: "error", lastErrorAt: new Date().toISOString(), lastError: message });
    if (once || explicitFile) throw error;
  } finally { scanBusy = false; }
}
if (!once && !explicitFile) {
  if (!dryRun) {
    void sendHeartbeat();
    setInterval(() => { void sendHeartbeat(); }, heartbeatMs);
  }
  await safeScan();
  setInterval(() => { void safeScan(); }, scanIntervalMs);
  setInterval(() => updateStatus({}), 30000);
} else {
  await safeScan();
  // One-shot imports must not advertise a persistent online watcher.
}
