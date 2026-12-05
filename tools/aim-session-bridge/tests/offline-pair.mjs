// Standalone offline test. No Bridge key, config, network client or ingestion.
import { createHash } from "node:crypto";
import { readFile, readdir, stat, writeFile } from "node:fs/promises";
import { basename, dirname, extname, resolve } from "node:path";
import { parseAimIsolated } from "../lib/aim-parse-worker.mjs";
import { attachAimProductionImportPolicy } from "../lib/production-import-policy.mjs";

const [xrzArg,xrkArg,dllArg,reportArg]=process.argv.slice(2);
if (!xrzArg || !xrkArg || !dllArg || !reportArg) throw Error("Usage: offline-pair.mjs XRZ XRK DLL REPORT");
const files=[resolve(xrzArg),resolve(xrkArg)];
if(extname(files[0]).toLowerCase()!==".xrz"||extname(files[1]).toLowerCase()!==".xrk")throw Error("Expected XRZ followed by XRK");
const dirs=[...new Set(files.map(dirname))];
const digest=async p=>createHash("sha256").update(await readFile(p)).digest("hex");
const snapshots=async()=>Promise.all(dirs.map(async d=>({directory:d,files:(await readdir(d)).sort()})));
const before=await snapshots();
const initialHashes=await Promise.all(files.map(digest));
const report={schema:"mm_aim_offline_pair_v1",bridge_version:"p2.9.5.3.4",mode:"offline_no_ingest",started_at:new Date().toISOString(),results:[],checks:{}};
for (const file of files) {
  let ticks=0;
  const start=Date.now();
  const timer=setInterval(()=>ticks++,100);
  try {
    console.log("Analisi locale: "+basename(file));
    const {parsed,hash,canonicalXrkSha256}=await parseAimIsolated(file,{fileStat:await stat(file),timingProvider:"aim_official_dll",aimDllPath:resolve(dllArg),watchFolders:dirs});
    const {payload,decision}=attachAimProductionImportPolicy(parsed.payload);
    const m=payload.metadata;
    report.results.push({file:basename(file),ok:true,source_sha256:hash,canonical_xrk_sha256:canonicalXrkSha256,elapsed_ms:Date.now()-start,event_loop_ticks:ticks,
      session_started_at:payload.started_at,session_ended_at:payload.ended_at,track:payload.track_name,driver:m.driver,vehicle:m.vehicle,logger_serial:m.logger_serial,logger_external_device_id:m.logger_external_device_id,
      date_validation:m.date_validation,timing_provider:m.timing_validation?.provider,lap_normalization:m.lap_normalization,
      laps_count:payload.laps_count,lap_times:payload.laps.map(l=>l.lap_time_seconds),track_seconds:payload.track_seconds,engine_seconds:payload.engine_seconds??null,
      best_lap_seconds:decision.derived.best_lap_seconds,max_speed:payload.max_speed??null,max_rpm:payload.max_rpm??null,policy_status:decision.status,blocking_reasons:decision.blocking_reasons});
  } catch(e) {
    report.results.push({file:basename(file),ok:false,error:e instanceof Error?e.message:String(e),elapsed_ms:Date.now()-start,event_loop_ticks:ticks});
  } finally {clearInterval(timer);}
}
const after=await snapshots();
const finalHashes=await Promise.all(files.map(digest));
const [a,b]=report.results;
const same=(k)=>a[k]!==null&&a[k]!==undefined&&JSON.stringify(a[k])===JSON.stringify(b[k]);
report.checks={
  both_parsed:a.ok&&b.ok,
  source_hashes_unchanged:JSON.stringify(initialHashes)===JSON.stringify(finalHashes),
  source_directories_unchanged:JSON.stringify(before)===JSON.stringify(after),
  original_hashes_match_worker:a.source_sha256===initialHashes[0]&&b.source_sha256===initialHashes[1],
  canonical_hash_equal:!!a.canonical_xrk_sha256&&a.canonical_xrk_sha256===b.canonical_xrk_sha256&&b.canonical_xrk_sha256===initialHashes[1],
  official_dll_both:a.timing_provider==="aim_official_dll"&&b.timing_provider==="aim_official_dll",
  policy_ready_both:a.policy_status==="ready"&&b.policy_status==="ready",
  same_session_start:same("session_started_at"),
  same_vehicle:same("vehicle"),
  same_logger:same("logger_serial")||same("logger_external_device_id"),
  same_laps:same("lap_times"),
  same_track_seconds:same("track_seconds"),
  same_engine_seconds:same("engine_seconds")
};
report.finished_at=new Date().toISOString();
report.pass=Object.values(report.checks).every(Boolean);
await writeFile(resolve(reportArg),JSON.stringify(report,null,2)+"\n",{flag:"wx"});
console.log("Esito locale: "+(report.pass?"PASS":"DA VERIFICARE"));
console.log("Report: "+resolve(reportArg));
process.exitCode=report.pass?0:1;
