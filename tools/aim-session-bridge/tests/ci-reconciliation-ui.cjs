// Real React components in a synthetic DOM with a strict mock Supabase adapter.
// No real URL, keys, user data or network requests.
const assert=require("node:assert/strict");
const fs=require("node:fs");
const path=require("node:path");
const ts=require("typescript");
const {createRequire}=require("node:module");
const {JSDOM}=createRequire(path.join(process.env.RUNNER_TEMP,"mm-ui-test","package.json"))("jsdom");
const dom=new JSDOM("<!doctype html><html><body></body></html>",{url:"http://localhost/"});
global.window=dom.window;global.document=dom.window.document;
global.HTMLElement=dom.window.HTMLElement;global.Event=dom.window.Event;
global.IS_REACT_ACT_ENVIRONMENT=true;
const React=require("react"),{act}=React,{createRoot}=require("react-dom/client"),{Simulate}=require("react-dom/test-utils");
const turn="00000000-0000-0000-0000-000000000123";
let lang="it",intents=[],receipt=null,failRead=false,failRpc=false,rows=[],rpcCalls=[],reads=[],delayRpc=null;
const mock={
 from(table){
  const filters={};const q={
   select(){return q},eq(k,v){filters[k]=v;return q},order(){return q},limit(){return q},
   maybeSingle(){return Promise.resolve(result())},
   then(resolve,reject){return Promise.resolve(result()).then(resolve,reject)}
  };
  function result(){
   reads.push({table,filters:{...filters}});
   if(failRead)return {error:{message:"unavailable"},data:null};
   if(table==="manual_aim_reconciliation_intents")return {data:intents.filter(x=>x.team_id===filters.team_id&&x.attempt_id===filters.attempt_id&&x.turn_id===filters.turn_id)};
   if(table==="manual_aim_reconciliation_receipts")return {data:receipt?.intent_id===filters.intent_id&&receipt?.team_id===filters.team_id?receipt:null};
   if(table==="connected_bridge_import_attempts")return {data:rows.filter(x=>x.team_id===filters.team_id)};
   throw Error("Unexpected table "+table);
  }return q;
 },
 async rpc(name,args){
  assert.equal(name,"authorize_manual_aim_reconciliation");rpcCalls.push({...args});
  if(delayRpc)await delayRpc;
  if(failRpc)return {error:{message:"request uncertain"},data:null};
  intents=[{id:"intent-1",team_id:"team-a",attempt_id:args.p_attempt,turn_id:args.p_turn,reason:args.p_reason,created_at:new Date().toISOString()}];
  return {data:"intent-1"};
 }
};
const modules={};
function load(name){
 if(modules[name])return modules[name];
 const file=path.join(process.cwd(),"components/connected",name+".tsx");
 const code=ts.transpileModule(fs.readFileSync(file,"utf8"),{compilerOptions:{module:ts.ModuleKind.CommonJS,jsx:ts.JsxEmit.ReactJSX,target:ts.ScriptTarget.ES2022,esModuleInterop:true}}).outputText;
 const mod={exports:{}};
 const req=id=>id==="@/lib/supabaseClient"?{supabase:mock}:id==="@/components/providers/LanguageProvider"?{useLanguage:()=>({language:lang,t:(_,fallback)=>fallback})}:id==="./ReconciliationApproval"?{__esModule:true,default:load("ReconciliationApproval")}:require(id);
 new Function("require","module","exports",code)(req,mod,mod.exports);
 return modules[name]=mod.exports.default;
}
const Approval=load("ReconciliationApproval"),History=load("ImportAttempts");
let host,root;
const flush=()=>new Promise(r=>setImmediate(r));
async function render(Component,props){await act(async()=>{root.render(React.createElement(Component,props));await flush()});}
async function fresh(Component,props){if(root)await act(async()=>root.unmount());host=document.createElement("div");document.body.replaceChildren(host);root=createRoot(host);await render(Component,props);}
function button(label){return [...host.querySelectorAll("button")].find(x=>x.textContent.trim()===label);}
function has(s){assert(host.textContent.includes(s),"Expected text: "+s);}
async function click(b){assert(b,"missing button");await act(async()=>{b.click();await flush()});}
async function fill(reason="  same session  "){const t=host.querySelector("textarea"),c=host.querySelector('input[type="checkbox"]');assert(t&&c);await act(async()=>{t.value=reason;Simulate.change(t);c.checked=true;Simulate.change(c);});}
const props={teamId:"team-a",attemptId:"attempt-a",turnId:turn,canAuthorize:true};
const stamp=new Date().toISOString();
const snapshot={schema:"manual_review_snapshot_v1",can_apply:false,candidate_limit_exceeded:false,car_id:"car-a",engine_seconds:300,track_seconds:300,laps_count:1,candidates:[{turn_id:turn,manual_minutes:30,manual_hours:0.5,logger_hours:300/3600,theoretical_delta_hours:-0.416666,recorded_at:stamp}]};
const row={id:"attempt-a",team_id:"team-a",bridge_id:"bridge-a",source_sha256:"abc",external_batch_id:"aim-xrk:abc",session_started_at:stamp,recorded_at:stamp,outcome:"review",reason_code:"manual_turn_review",session_id:null,review_snapshot:snapshot};
(async()=>{
 try{
  await fresh(Approval,props);assert(button("Autorizza riconciliazione").disabled);
  await fill("   ");assert(button("Autorizza riconciliazione").disabled);
  await fill();assert(!button("Autorizza riconciliazione").disabled);
  let release;delayRpc=new Promise(r=>release=r);
  const submit=button("Autorizza riconciliazione");
  await act(async()=>{submit.click();submit.click();await flush()});
  assert.equal(rpcCalls.length,1);assert.deepEqual(rpcCalls[0],{p_attempt:"attempt-a",p_turn:turn,p_reason:"same session"});
  await act(async()=>{release();await flush()});delayRpc=null;
  has("Autorizzata per questo tentativo");has("Le ore non sono ancora rettificate.");assert(!button("Autorizza riconciliazione"));
  receipt={intent_id:"intent-1",team_id:"team-a",session_id:"session-1",applied_at:stamp};
  await click(button("Aggiorna stato"));has("Riconciliazione applicata");has("session-1");
  await render(Approval,{...props,teamId:"team-b",canAuthorize:false});
  assert(!host.textContent.includes("session-1"));has("Consultazione soltanto.");assert(!host.querySelector("textarea"));
  intents=[];receipt=null;failRead=true;
  await fresh(Approval,props);has("Registro autorizzazioni non disponibile");assert(!button("Autorizza riconciliazione"));
  failRead=false;await click(button("Aggiorna stato"));await fill();failRpc=true;await click(button("Autorizza riconciliazione"));has("request uncertain");assert(!button("Autorizza riconciliazione"));
  failRpc=false;await click(button("Aggiorna stato"));assert(button("Autorizza riconciliazione").disabled);
  intents=[{id:"old",team_id:"team-a",attempt_id:"attempt-a",turn_id:turn,reason:"expired",created_at:new Date(Date.now()-90000000).toISOString()}];
  lang="en";await fresh(Approval,props);has("Approval expired");assert(button("Approve reconciliation").disabled);
  intents[0].created_at="invalid";await click(button("Refresh status"));has("Approval register unavailable");assert(!button("Approve reconciliation"));
  intents=[];rows=[row,{...row,id:"ambiguous",review_snapshot:{...snapshot,candidates:[...snapshot.candidates,...snapshot.candidates]}},{...row,id:"foreign",team_id:"team-b",bridge_id:"SECRET-OTHER-TEAM"}];
  await fresh(History,{teamId:"team-a",canAuthorizeReconciliation:true});
  has("AiM import attempts");has("Compare turns and hours");assert.equal([...host.querySelectorAll("button")].filter(x=>x.textContent==="Manage reconciliation").length,1);
  assert(!host.textContent.includes("SECRET-OTHER-TEAM"));
  await click(button("Manage reconciliation"));has("Reconciliation approval");
  await render(History,{teamId:"team-b",canAuthorizeReconciliation:false});assert(!host.textContent.includes("Reconciliation approval"));has("SECRET-OTHER-TEAM");
  assert(reads.every(r=>typeof r.filters.team_id==="string"));
  console.log("PASS actual React approval and history interactions: explicit confirmation, duplicate-click protection, pending/applied, tenant switch, read-only, uncertain response, expiry, malformed dates, EN and ambiguous candidates");
 }finally{if(root)await act(async()=>root.unmount());dom.window.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
