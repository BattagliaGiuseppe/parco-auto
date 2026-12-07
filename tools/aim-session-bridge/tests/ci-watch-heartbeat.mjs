// Real watcher, real isolated worker and policy, synthetic parser and loopback HTTP only.
import assert from "node:assert/strict";
import {createServer} from "node:http";
import {spawn,execFile} from "node:child_process";
import {promisify} from "node:util";
import {mkdtemp,mkdir,copyFile,writeFile,readFile,readdir,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join,dirname} from "node:path";
import {fileURLToPath} from "node:url";
import {setTimeout as delay} from "node:timers/promises";
const root=dirname(fileURLToPath(import.meta.url));
const dir=await mkdtemp(join(tmpdir(),"mm-watch-ci-"));
const watch=join(dir,"watch"),statePath=join(dir,"state.json"),statusPath=join(dir,"status.json");
const key="CI-only-synthetic-bridge-key";
const calls=[];let ingestMode="review";let child;let output="";
const server=createServer(async(req,res)=>{
 try{
  assert.equal(req.method,"POST");assert.equal(req.headers["x-bridge-key"],key);
  let raw="";for await(const chunk of req)raw+=chunk;
  const body=JSON.parse(raw);calls.push({path:req.url,body,at:Date.now()});
  let code=200,data={ok:true};
  if(req.url==="/api/connected/bridge-resolve")data={status:"resolved",safe_to_ingest:true,resolved_car_name:"CI only"};
  else if(req.url==="/api/connected/bridge-ingest"){
   assert.equal(req.headers["x-logger-adapter"],"aim_race_studio_v1");
   assert.equal(body.payload.metadata.production_import_policy.status,"ready");
   assert.equal(body.external_batch_id,"aim-xrk:"+body.payload.metadata.canonical_xrk_sha256);
   if(ingestMode==="review"){code=409;data={import_rejected:true,reason_code:"manual_turn_review",error:"Synthetic conflict"};}
   else{data={duplicate:true,session_id:"ci-session",batch_id:"ci-batch"};}
  }else if(req.url!=="/api/connected/bridge-heartbeat"){code=404;data={error:"unexpected path"};}
  res.writeHead(code,{"Content-Type":"application/json"});res.end(JSON.stringify(data));
 }catch(e){res.writeHead(500);res.end(JSON.stringify({error:String(e)}));}
});
async function json(path){try{return JSON.parse(await readFile(path,"utf8"));}catch{return null;}}
async function until(test,ms=55000){
 const deadline=Date.now()+ms;
 while(Date.now()<deadline){
  if(child&&child.exitCode!==null)throw new Error("Bridge exited early: "+output);
  const value=await test();if(value)return value;
  await delay(150);
 }
 throw new Error("Watch test deadline exceeded: "+output);
}
async function stop(){
 if(!child)return;
 if(child.exitCode===null&&child.signalCode===null){
  if(process.platform==="win32")await promisify(execFile)("taskkill.exe",["/PID",String(child.pid),"/T","/F"],{timeout:10000}).catch(()=>child.kill());
  else child.kill("SIGTERM");
 }
 await Promise.race([new Promise(resolve=>child.once("close",resolve)),delay(2000)]);
 child=null;
}
function start(args=[]){
 output="";
 child=spawn(process.execPath,[join(dir,"src.mjs"),"--config",join(dir,"config.json"),...args],
 {cwd:dir,env:{...process.env,MM_BRIDGE_KEY:key},stdio:["ignore","pipe","pipe"],windowsHide:true});
 child.stdout.on("data",b=>output+=b);child.stderr.on("data",b=>output+=b);
}
try{
 await mkdir(watch);await mkdir(join(dir,"lib"));
 for(const file of ["src.mjs","lib/aim-parse-worker.mjs","lib/import-outcome.mjs","lib/production-import-policy.mjs"]){
  await copyFile(join(root,"..",file),join(dir,file));
 }
 await writeFile(join(dir,"lib/aim-official-dll-provider.mjs"),"export const officialAimDllAvailable=()=>true;");
 await writeFile(join(dir,"lib/aim-parser.mjs"),[
  'export function parseAimSession(buffer,options){',
  'if(options.fileName==="slow.xrk"){const end=Date.now()+17500;while(Date.now()<end){}}',
  'return {payload:{started_at:"2026-06-26T10:00:00Z",ended_at:"2026-06-26T10:06:00Z",track_seconds:300,engine_seconds:295,laps_count:2,laps:[{lap_number:1,lap_time_seconds:120},{lap_number:2,lap_time_seconds:120}],track_name:"CI Track",metadata:{date_validation:{status:"validated",official_ingest_ready:true},timing_validation:{provider:"aim_official_dll",official_ingest_ready:true},lap_normalization:{method:"race_studio_boundary_semantics_v1",confidence:"high",out_lap:{duration_seconds:30},in_lap:{duration_seconds:30}},quality:{max_speed_unit_known:true}}}};',
  '}'
 ].join("\n"));
 await new Promise(resolve=>server.listen(0,"127.0.0.1",resolve));
 await writeFile(join(dir,"config.json"),JSON.stringify({apiBaseUrl:"http://127.0.0.1:"+server.address().port,watchFolders:[watch],stateFile:statePath,statusFile:statusPath,stableSeconds:5,scanIntervalSeconds:2,heartbeatSeconds:15,ignoreExistingOnFirstRun:true}));
 const baseline=join(watch,"existing.xrk"),slow=join(watch,"slow.xrk");
 await writeFile(baseline,"old synthetic data");
 start();
 await until(async()=>Object.values((await json(statePath))?.files||{}).some(x=>x.status==="baseline_ignored"));
 assert.equal(calls.filter(x=>x.path.endsWith("bridge-ingest")).length,0);
 await writeFile(slow,"new synthetic data");
 const review=await until(async()=>Object.values((await json(statePath))?.files||{}).find(x=>x.status==="routing_conflict"));
 assert.equal(review.route.reason_code,"manual_turn_review");
 assert(Date.parse(review.nextRoutingRetryAt)>Date.now()+270000);
 assert(calls.some(x=>x.path.endsWith("bridge-heartbeat")&&x.body.state==="processing"),"No heartbeat during slow parser");
 assert.equal(calls.filter(x=>x.path.endsWith("bridge-ingest")).length,1);
 assert.deepEqual((await readdir(watch)).sort(),["existing.xrk","slow.xrk"]);
 await delay(2500);assert.equal(calls.filter(x=>x.path.endsWith("bridge-ingest")).length,1);
 console.log("PASS watcher baseline, heartbeat during slow parser, conflict preservation and retry delay");
 await stop();
 ingestMode="duplicate";
 start(["--file",slow]);
 const exit=await new Promise(resolve=>child.once("close",resolve));
 assert.equal(exit,0,output);
 const saved=await json(statePath);assert(saved);
 const files=Object.values(saved.files);
 assert(files.some(x=>x.status==="baseline_ignored"));
 assert(files.some(x=>x.status==="uploaded"&&x.result.duplicate===true));
 assert.equal(calls.filter(x=>x.path.endsWith("bridge-ingest")).length,2);
 console.log("PASS watcher restart and explicit retry with confirmed duplicate; state preserved");
}finally{
 await stop();
 await new Promise(resolve=>server.close(resolve));
 await rm(dir,{recursive:true,force:true,maxRetries:4,retryDelay:200});
}
