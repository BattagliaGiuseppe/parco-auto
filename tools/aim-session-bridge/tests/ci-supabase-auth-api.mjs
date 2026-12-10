// Real local Auth and Data API, synthetic users and rows only.
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {execFileSync} from "node:child_process";
import {randomUUID,createHash} from "node:crypto";
import {setTimeout as delay} from "node:timers/promises";
import {classifyImportOutcome} from "../lib/import-outcome.mjs";
const status=JSON.parse(readFileSync(process.argv[2],"utf8"));
const url=new URL(status.API_URL),db=new URL(status.DB_URL);
for(const u of [url,db])assert(["127.0.0.1","localhost"].includes(u.hostname),"Local endpoints only");
assert.equal(url.port,"54321");assert.equal(db.port,"54322");
const anon=status.ANON_KEY;assert(anon,"Missing local anon key");
async function req(path,{token=anon,method="GET",body}={}){
 const r=await fetch(new URL(path,url),{method,headers:{apikey:anon,Authorization:"Bearer "+token,"Content-Type":"application/json"},body:body===undefined?undefined:JSON.stringify(body)});
 const text=await r.text();let data;try{data=JSON.parse(text)}catch{data=text;}
 return {status:r.status,ok:r.ok,data};
}
function ok(r,label){assert(r.ok,label+" failed HTTP "+r.status+" "+(r.data?.code||""));return r.data;}
function denied(r,label){assert([401,403].includes(r.status),label+" unexpectedly returned "+r.status);}
function sql(s,vars={}){
 const args=[db.toString(),"-X","-qAt","-v","ON_ERROR_STOP=1"];
 for(const [k,v] of Object.entries(vars))args.push("-v",k+"="+v);
 return execFileSync("psql",args,{input:s,encoding:"utf8",stdio:["pipe","pipe","pipe"]}).trim();
}
async function account(){
 const email="ci-"+randomUUID()+"@example.com",password=randomUUID()+"aA9!";
 ok(await req("/auth/v1/signup",{method:"POST",body:{email,password}}),"signup");
 const session=ok(await req("/auth/v1/token?grant_type=password",{method:"POST",body:{email,password}}),"login");
 const id=session.user.id;assert(/^[a-f0-9-]{36}$/i.test(id));assert(session.access_token);
 return {id,token:session.access_token};
}
const owner=await account(),reader=await account(),foreign=await account();
const team="00000000-0000-0000-0000-000000000001",car="00000000-0000-0000-0000-000000000101",turn=randomUUID(),event=randomUUID(),eventCar=randomUUID();
const when="2026-06-27T10:00:00Z",hash=createHash("sha256").update("local-supabase-auth-api-smoke").digest("hex");
sql([
"insert into public.team_users(id,team_id,auth_user_id,role,is_active) values",
" (gen_random_uuid(),'00000000-0000-0000-0000-000000000001',:'owner','owner',true),",
" (gen_random_uuid(),'00000000-0000-0000-0000-000000000001',:'reader','ci_api_reader',true),",
" (gen_random_uuid(),'00000000-0000-0000-0000-000000000002',:'foreign','owner',true);",
"insert into public.role_permissions values('ci_api_reader','devices.view'),('ci_api_reader','events.view');",
"select set_config('request.jwt.claim.sub',:'owner',false);",
"select set_config('request.jwt.claims',json_build_object('sub',:'owner','role','authenticated')::text,false);",
"insert into public.events(id,team_id,date,end_date) values(:'event',:'team','2026-06-27','2026-06-27');",
"insert into public.event_cars(id,team_id,event_id,car_id) values(:'ec',:'team',:'event',:'car');",
"insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at,notes) values(:'turn',:'team',:'ec','turn',30,:'when','api staging smoke');"
].join("\n"),{owner:owner.id,reader:reader.id,foreign:foreign.id,event,ec:eventCar,turn,team,car,when});
const baseline=Number(sql("select hours from public.cars where id=:'car';",{car}));
const identity=JSON.parse(sql("select public.ci_identity(:'when'::timestamptz,:'hash');",{when,hash}));
const payload=JSON.parse(sql("select public.ci_payload(:'when'::timestamptz,:'hash',:'hash');",{when,hash}));
const ingest={p_bridge_key:"fixture-team1-bridge-A-key",p_identity:{...identity,vehicle_profile:"CI Stage Car"},p_external_batch_id:"aim-xrk:"+hash,p_payload:payload};
const rpc=(name,body,token)=>req("/rest/v1/rpc/"+name,{method:"POST",body,token});
const journal="/rest/v1/connected_bridge_import_attempts?select=id,reason_code&source_sha256=eq."+hash;
const approvals="/rest/v1/manual_aim_reconciliation_intents?select=id,reason&turn_id=eq."+turn;
const receipts="/rest/v1/manual_aim_reconciliation_receipts?select=intent_id,session_id&turn_id=eq."+turn;
for(let i=0;i<30;i++){
 const r=await req(journal,{token:owner.token});if(r.ok)break;
 if(i===29)throw Error("PostgREST schema unavailable HTTP "+r.status);await delay(1000);
}
const web=process.env.MM_CI_WEB_URL;
async function bridgePost(body,key=ingest.p_bridge_key){
 if(!web)return rpc("ingest_connected_session_from_bridge",body);
 const u=new URL(web);assert.equal(u.origin,"http://127.0.0.1:3100");
 const r=await fetch(new URL("/api/connected/bridge-ingest",u),{method:"POST",
 headers:{"Content-Type":"application/json","x-bridge-key":key,"x-logger-adapter":"aim_race_studio_v1"},
 body:JSON.stringify({identity:body.p_identity,external_batch_id:body.p_external_batch_id,payload:body.p_payload})});
 return {status:r.status,ok:r.ok,data:await r.json()};
}
if(web){
 // Exercise the real baseline routing and heartbeat RPCs through Next HTTP.
 const origin=new URL(web);assert.equal(origin.origin,"http://127.0.0.1:3100");
 async function bridgeEndpoint(endpoint,body,key=ingest.p_bridge_key){
  const r=await fetch(new URL("/api/connected/"+endpoint,origin),{method:"POST",
   headers:{"Content-Type":"application/json","x-bridge-key":key},body:JSON.stringify(body)});
  return {status:r.status,ok:r.ok,data:await r.json()};
 }
 const health={bridge_version:"p2.9.5.3.4",state:"processing",machine_name:"CI synthetic machine",aim_dll_present:true,timing_provider:"aim_official_dll",watch_folders_total:1,watch_folders_available:1};
 const beat=ok(await bridgeEndpoint("bridge-heartbeat",health),"real heartbeat");assert.equal(beat.ok,true);
 assert.equal(sql("select runtime_state from public.connected_bridges where id='00000000-0000-0000-0000-000000000501';"),"processing");
 assert.equal(sql("select health_payload->>'aim_dll_present' from public.connected_bridges where id='00000000-0000-0000-0000-000000000501';"),"true");
 assert.equal((await bridgeEndpoint("bridge-heartbeat",health,"invalid-synthetic-bridge-key")).status,401);
 const routeBody={identity:ingest.p_identity};
 const unmapped=ok(await bridgeEndpoint("bridge-resolve",routeBody),"unknown vehicle");
 assert.equal(unmapped.status,"needs_mapping");assert.equal(unmapped.safe_to_ingest,false);
 assert.equal(unmapped.reason_code,"vehicle_alias_unmapped");assert.equal(unmapped.resolved_device_id,"00000000-0000-0000-0000-000000000111");
 const map={p_team_id:team,p_observation_id:unmapped.observation_id,p_car_id:car,p_device_id:unmapped.resolved_device_id,p_replace_conflicts:false};
 const readerMap=await rpc("apply_connected_routing_mapping",map,reader.token);assert(!readerMap.ok,"reader mapping accepted");
 const foreignMap=await rpc("apply_connected_routing_mapping",map,foreign.token);assert(!foreignMap.ok,"foreign mapping accepted");
 const anonMap=await rpc("apply_connected_routing_mapping",map);assert(!anonMap.ok,"anonymous mapping accepted");
 const mapped=ok(await rpc("apply_connected_routing_mapping",map,owner.token),"owner mapping");
 assert.equal(mapped.safe_to_ingest,false);assert.equal(mapped.status,"mapping_configured_retry_required");
 const resolved=ok(await bridgeEndpoint("bridge-resolve",routeBody),"resolver retry");
 assert.equal(resolved.status,"resolved");assert.equal(resolved.safe_to_ingest,true);
 assert.equal(resolved.resolved_car_id,car);assert.equal(resolved.resolved_device_id,map.p_device_id);assert.equal(resolved.observation_id,unmapped.observation_id);
 const alreadyResolved=await rpc("apply_connected_routing_mapping",map,owner.token);assert(!alreadyResolved.ok,"resolved observation changed");
 // A different authorized team cannot use the first team's vehicle alias.
 const otherRoute=ok(await bridgeEndpoint("bridge-resolve",routeBody,"fixture-team2-bridge-A-key"),"other team route");
 assert.equal(otherRoute.safe_to_ingest,false);assert.notEqual(otherRoute.resolved_car_id,car);
 console.log("PASS exact baseline heartbeat, routing, authorized mapping, mandatory re-resolution and tenant isolation through Next HTTP");
 const missing=await bridgePost(ingest,"");
 assert.equal(missing.status,401);
 const bad=await bridgePost({...ingest,p_identity:{...identity,file_sha256:"not-a-hash"}});
 assert.equal(bad.status,400);
 const invalidKey=await bridgePost(ingest,"invalid-synthetic-bridge-key");
 assert.equal(invalidKey.status,401);
 assert.equal(classifyImportOutcome(invalidKey.status,invalidKey.data).kind,"retry");
}
const reviewResponse=await bridgePost(ingest);
if(web){
 assert.equal(reviewResponse.status,409);
 assert.equal(classifyImportOutcome(reviewResponse.status,reviewResponse.data).kind,"review");
}else ok(reviewResponse,"bridge review");
assert.equal(reviewResponse.data.reason_code,"manual_turn_review");
const j=ok(await req(journal,{token:owner.token}),"owner journal");assert.equal(j.length,1);
assert.deepEqual(ok(await req(journal,{token:foreign.token}),"foreign journal"),[]);
const approval={p_attempt:j[0].id,p_turn:turn,p_reason:"same session verified"};
denied(await rpc("authorize_manual_aim_reconciliation",approval,reader.token),"reader approval");
denied(await rpc("authorize_manual_aim_reconciliation",approval,foreign.token),"foreign approval");
denied(await rpc("authorize_manual_aim_reconciliation",approval),"anonymous approval");
const parts=owner.token.split(".");parts[2]=(parts[2][0]==="A"?"B":"A")+parts[2].slice(1);
denied(await req(approvals,{token:parts.join(".")}),"invalid signature");
const intent=ok(await rpc("authorize_manual_aim_reconciliation",approval,owner.token),"owner approval");
assert.equal(typeof intent,"string");
assert.equal(Number(sql("select hours from public.cars where id=:'car';",{car})),baseline);
assert.equal(ok(await req(approvals,{token:reader.token}),"reader approval read").length,1);
assert.deepEqual(ok(await req(approvals,{token:foreign.token}),"foreign approval read"),[]);
denied(await req("/rest/v1/manual_aim_reconciliation_intents?id=eq."+intent,{token:owner.token,method:"PATCH",body:{reason:"forged"}}),"direct approval write");
const appliedResponse=await bridgePost(ingest);
const applied=ok(appliedResponse,"approved Bridge import");
if(web)assert.deepEqual(classifyImportOutcome(appliedResponse.status,applied),{kind:"uploaded",reason:"imported"});
assert.equal(applied.duplicate,false);assert.equal(applied.reconciliation_status,"reconciled");
const duplicateResponse=await bridgePost(ingest);
const duplicate=ok(duplicateResponse,"repeat Bridge import");
if(web)assert.deepEqual(classifyImportOutcome(duplicateResponse.status,duplicate),{kind:"uploaded",reason:"duplicate"});
assert.equal(duplicate.duplicate,true);
const got=ok(await req(receipts,{token:owner.token}),"owner receipt");assert.equal(got.length,1);assert.equal(got[0].intent_id,intent);
assert.deepEqual(ok(await req(receipts,{token:foreign.token}),"foreign receipt"),[]);
assert(Math.abs(Number(sql("select hours from public.cars where id=:'car';",{car}))-(baseline-0.5+300/3600))<1e-8);
assert.equal(sql("select count(*) from public.connected_hour_ledger where connected_session_id=:'id';",{id:applied.session_id}),"1");
console.log("PASS actual Auth sign-up/login, signed JWT, invalid signature, PostgREST RLS, owner approval, anonymous Bridge, exactly-once official hours and receipt");
if(web)console.log("PASS actual Next HTTP endpoint: authentication, malformed identity, manual conflict 409, approved import, duplicate and Bridge outcome classification");
