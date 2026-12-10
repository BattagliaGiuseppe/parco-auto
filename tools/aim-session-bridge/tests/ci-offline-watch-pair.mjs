// Run the actual offline acceptance harness with a synthetic DLL/parser in CI.
import assert from "node:assert/strict";
import {mkdtemp,mkdir,copyFile,writeFile,readFile,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join,dirname} from "node:path";
import {fileURLToPath} from "node:url";
import {spawn} from "node:child_process";
const root=dirname(fileURLToPath(import.meta.url));
const dir=await mkdtemp(join(tmpdir(),"mm-offline-harness-ci-"));
try{
 for(const d of ["lib","tests","originals"])await mkdir(join(dir,d));
 for(const f of ["src.mjs","lib/aim-parse-worker.mjs","lib/import-outcome.mjs","lib/production-import-policy.mjs","tests/offline-watch-pair.mjs"])await copyFile(join(root,"..",f),join(dir,f));
 await writeFile(join(dir,"lib/aim-official-dll-provider.mjs"),"export const officialAimDllAvailable=()=>true;");
 await writeFile(join(dir,"lib/aim-parser.mjs"),[
 'import {writeFileSync} from "node:fs";',
 'export function parseAimSession(buffer,options){',
 'if(options.fileName.endsWith(".xrz")){const end=Date.now()+17500;while(Date.now()<end){};writeFileSync(options.filePath.slice(0,-4)+".xrk","canonical synthetic data");}',
 'return {payload:{started_at:"2026-06-26T10:00:00Z",ended_at:"2026-06-26T10:06:00Z",track_seconds:300,engine_seconds:295,laps_count:2,laps:[{lap_number:1,lap_time_seconds:120},{lap_number:2,lap_time_seconds:120}],track_name:"CI Track",metadata:{date_validation:{status:"validated",official_ingest_ready:true},timing_validation:{provider:"aim_official_dll",official_ingest_ready:true},lap_normalization:{method:"race_studio_boundary_semantics_v1",confidence:"high",out_lap:{duration_seconds:30},in_lap:{duration_seconds:30}},quality:{max_speed_unit_known:true}}}};',
 '}'].join("\n"));
 const xrz=join(dir,"originals","sample.xrz"),xrk=join(dir,"originals","sample.xrk"),dll=join(dir,"MatLabXRK.dll"),report=join(dir,"report.json");
 await writeFile(xrz,"compressed synthetic data");await writeFile(xrk,"canonical synthetic data");await writeFile(dll,"not a real dll");
 const child=spawn(process.execPath,[join(dir,"tests/offline-watch-pair.mjs"),xrz,xrk,dll,report],{stdio:"inherit",windowsHide:true});
 const code=await new Promise((ok,fail)=>{child.once("close",ok);child.once("error",fail);});
 const result=JSON.parse(await readFile(report,"utf8"));
 assert.equal(code,0,JSON.stringify(result));assert.equal(result.pass,true);assert.equal(Object.keys(result.checks).length,13);
 console.log("PASS offline integrated acceptance harness (synthetic parser; no network beyond loopback)");
}finally{await rm(dir,{recursive:true,force:true,maxRetries:4,retryDelay:200});}
