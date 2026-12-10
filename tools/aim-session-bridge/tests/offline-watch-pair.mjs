// Real Bridge watcher + installed AiM DLL, isolated local HTTP simulation.
 // No production endpoint, actual key, or writes to installed application/state.
import assert from "node:assert/strict";
import {createServer} from "node:http";
import {spawn,execFile} from "node:child_process";
import {promisify} from "node:util";
import {createHash} from "node:crypto";
import {mkdtemp,mkdir,copyFile,writeFile,readFile,readdir,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join,dirname,basename,resolve,extname} from "node:path";
import {fileURLToPath} from "node:url";
import {setTimeout as delay} from "node:timers/promises";

const [xrzArg,xrkArg,dllArg,reportArg]=process.argv.slice(2);
if(!xrzArg||!xrkArg||!dllArg||!reportArg)throw Error("Usage: offline-watch-pair.mjs XRZ XRK DLL REPORT");
const files=[resolve(xrzArg),resolve(xrkArg)];
assert.equal(extname(files[0]).toLowerCase(),".xrz");
assert.equal(extname(files[1]).toLowerCase(),".xrk");
const app=resolve(dirname(fileURLToPath(import.meta.url)),"..");
const root=await mkdtemp(join(tmpdir(),"mm-offline-watch-"));
const watch=join(root,"watch"),statePath=join(root,"state.json"),statusPath=join(root,"status.json"),cfg=join(root,"config.json");
const key="offline-loopback-synthetic-bridge-key";
const report={schema:"mm_aim_offline_watcher_v1",bridge_version:"p2.9.5.3.4",mode:"loopback_simulation_no_production",started_at:new Date().toISOString(),checks:{},requests:{heartbeat:0,heartbeat_processing:0,resolve:0,ingest:0},summaries:[],simulated_hours_applications:0};
let child=null,exitPromise=null,log="",serverError=null,phase="review",accepted=null;
const digest=async p=>createHash("sha256").update(await readFile(p)).digest("hex");
const check=(name,value)=>{report.checks[name]=Boolean(value);assert(value,name);};
const originalHashes=await Promise.all(files.map(digest));
const originalDirs=[...new Set(files.map(dirname))];
const snapshot=()=>Promise.all(originalDirs.map(async d=>(await readdir(d)).sort()));
const beforeDirs=await snapshot();
const server=createServer(async(req,res)=>{
 try{
  assert.equal(req.method,"POST");assert.equal(req.headers["x-bridge-key"],key);
  let raw="";for await(const chunk of req){raw+=chunk;if(raw.length>4_000_000)throw Error("request too large");}
  const body=JSON.parse(raw);
  let code=200,data={ok:true};
  if(req.url==="/api/connected/bridge-heartbeat"){
   report.requests.heartbeat++;
   if(body.state==="processing")report.requests.heartbeat_processing++;
  }else if(req.url==="/api/connected/bridge-resolve"){
   report.requests.resolve++;
   data={status:"resolved",safe_to_ingest:true,resolved_car_name:"OFFLINE SIMULATION"};
  }else if(req.url==="/api/connected/bridge-ingest"){
   report.requests.ingest++;
   assert.equal(req.headers["x-logger-adapter"],"aim_race_studio_v1");
   const p=body.payload,m=p.metadata;
   assert.equal(m.production_import_policy.status,"ready");
   assert.equal(m.timing_validation.provider,"aim_official_dll");
   assert.equal(m.canonical_xrk_sha256,originalHashes[1]);
   assert.equal(body.external_batch_id,"aim-xrk:"+originalHashes[1]);
   const summary={raw_sha256:m.source_file_sha256,canonical_sha256:m.canonical_xrk_sha256,started_at:p.started_at,laps:p.laps.map(l=>l.lap_time_seconds),track_seconds:p.track_seconds,engine_seconds:p.engine_seconds,phase};
   report.summaries.push(summary);
   if(phase==="review"){code=409;data={import_rejected:true,reason_code:"manual_turn_review",error:"Offline simulated review"};}
   else if(!accepted){
    accepted=summary;report.simulated_hours_applications++;
    data={duplicate:false,session_id:"offline-session",batch_id:"offline-batch"};
   }else{
    for(const k of ["canonical_sha256","started_at","laps","track_seconds","engine_seconds"])assert.deepEqual(summary[k],accepted[k]);
    data={duplicate:true,session_id:"offline-session",batch_id:"offline-batch"};
   }
  }else throw Error("Unexpected local endpoint");
  res.writeHead(code,{"Content-Type":"application/json"});res.end(JSON.stringify(data));
 }catch(e){serverError=String(e);res.writeHead(500);res.end(JSON.stringify({error:"offline assertion failed"}));}
});
async function json(path){try{return JSON.parse(await readFile(path,"utf8"));}catch{return null;}}
async function until(test,ms=220000){
 const deadline=Date.now()+ms;
 while(Date.now()<deadline){
  if(serverError)throw Error(serverError);
  if(child&&(child.exitCode!==null||child.signalCode!==null))throw Error("Bridge stopped unexpectedly");
  const v=await test();if(v)return v;
  await delay(200);
 }
 throw Error("Offline watcher deadline exceeded");
}
function start(args=[]){
 log="";
 // Explicit synthetic key; avoid inherited credentials from the environment.
 const env={...process.env,MM_BRIDGE_KEY:key};
 delete env.MM_DEVICE_KEY;delete env.NODE_OPTIONS;
 child=spawn(process.execPath,[join(app,"src.mjs"),"--config",cfg,...args],{cwd:root,env,stdio:["ignore","pipe","pipe"],windowsHide:true});
 exitPromise=new Promise((res,rej)=>{child.once("close",res);child.once("error",rej);});
 child.stdout.on("data",b=>{log=(log+b).slice(-6000);});
 child.stderr.on("data",b=>{log=(log+b).slice(-6000);});
}
async function stop(){
 if(!child)return;
 if(child.exitCode===null&&child.signalCode===null){
  if(process.platform==="win32")await promisify(execFile)("taskkill.exe",["/PID",String(child.pid),"/T","/F"],{timeout:10000}).catch(()=>child.kill());
  else child.kill("SIGTERM");
 }
 await Promise.race([exitPromise,delay(8000)]);
 child=null;exitPromise=null;
}
async function one(file){
 start(["--file",file]);
 const code=await Promise.race([exitPromise,delay(220000,"timeout",{ref:false})]);
 if(code==="timeout"){await stop();throw Error("One-shot timeout");}
 assert.equal(code,0,"One-shot process failed");
 if(serverError)throw Error(serverError);
 const result=(await json(statePath))?.files?.[file];
 assert.equal(result?.status,"uploaded","One-shot not confirmed: "+(result?.errorMessage||result?.blockedReason||result?.status||"no state"));
 await stop();
 return result;
}
try{
 await mkdir(watch);
 const baseline=join(watch,"baseline-ignored.xrk"),xrz=join(watch,basename(files[0])),xrk=join(watch,basename(files[1]));
 assert.notEqual(baseline,xrk);
 await writeFile(baseline,"offline baseline sentinel");
 await new Promise((ok,fail)=>{server.once("error",fail);server.listen(0,"127.0.0.1",ok);});
 const endpoint="http://127.0.0.1:"+server.address().port;
 await writeFile(cfg,JSON.stringify({apiBaseUrl:endpoint,watchFolders:[watch],stateFile:statePath,statusFile:statusPath,stableSeconds:5,scanIntervalSeconds:2,heartbeatSeconds:15,ignoreExistingOnFirstRun:true,aimDllPath:resolve(dllArg),timingProvider:"aim_official_dll",bridgeKeyEnv:"MM_BRIDGE_KEY"}));
 start();
 await until(async()=> (await json(statePath))?.files?.[baseline]?.status==="baseline_ignored");
 check("baseline_ignored_without_ingest",report.requests.ingest===0);
 await copyFile(files[0],xrz);
 const pending=await until(async()=>{
  const v=(await json(statePath))?.files?.[xrz];
  if(v?.status==="error")throw Error("Lettura AiM fallita: "+(v.errorMessage||"errore non dettagliato"));
  if(["policy_blocked","metadata_blocked","routing_blocked","routing_needs_mapping"].includes(v?.status))throw Error("Sessione non ammessa al collaudo: "+v.status+" "+(v.blockedReason||v.route?.reason_code||""));
  return v?.status==="routing_conflict"?v:null;
 });
 check("review_persisted",pending.route.reason_code==="manual_turn_review"&&report.requests.ingest===1);
 check("controlled_review_retry",Date.parse(pending.nextRoutingRetryAt)>Date.now()+270000);
 check("heartbeat_received_while_processing",report.requests.heartbeat_processing>0);
 check("no_generated_xrk_in_watch_folder",(await readdir(watch)).length===2);
 await stop();
 phase="approved_simulation";
 const first=await one(xrz);
 check("confirmed_import_after_restart",first.result.duplicate===false);
 await copyFile(files[1],xrk);
 const second=await one(xrk);
 check("confirmed_equivalent_duplicate",second.result.duplicate===true&&first.externalBatchId===second.externalBatchId);
 check("single_simulated_hours_application",report.simulated_hours_applications===1&&report.requests.ingest===3);
 check("raw_pair_identity",report.summaries[0].raw_sha256===originalHashes[0]&&report.summaries[2].raw_sha256===originalHashes[1]);
 check("baseline_preserved",(await json(statePath))?.files?.[baseline]?.status==="baseline_ignored");
 check("watch_contents_unchanged",JSON.stringify((await readdir(watch)).sort())===JSON.stringify([basename(baseline),basename(xrz),basename(xrk)].sort()));
 check("original_file_hashes_unchanged",JSON.stringify(await Promise.all(files.map(digest)))===JSON.stringify(originalHashes));
 check("original_directory_contents_unchanged",JSON.stringify(await snapshot())===JSON.stringify(beforeDirs));
}catch(e){report.error=e instanceof Error?e.message:String(e);report.log_tail=log;process.exitCode=1;}
finally{
 await stop();
 if(server.listening)await new Promise(ok=>server.close(ok));
 await rm(root,{recursive:true,force:true,maxRetries:4,retryDelay:200});
 report.finished_at=new Date().toISOString();report.pass=!report.error&&Object.values(report.checks).every(Boolean)&&Object.keys(report.checks).length===13;
 // Never send this report automatically.
 await writeFile(resolve(reportArg),JSON.stringify(report,null,2)+"\n",{flag:"wx"});
 console.log("Esito test integrato locale: "+(report.pass?"PASS":"DA VERIFICARE"));
 if(!report.pass)process.exitCode=1;
}
