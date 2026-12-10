"use client";
import {useCallback,useEffect,useRef,useState} from "react";
import {supabase} from "@/lib/supabaseClient";
import ReconciliationApproval from "./ReconciliationApproval";
import {useLanguage} from "@/components/providers/LanguageProvider";

type Attempt={id:string;bridge_id:string;source_sha256:string;external_batch_id:string;session_started_at:string;outcome:string;reason_code:string;session_id:string|null;recorded_at:string;review_snapshot:unknown};
const labelsIt:Record<string,string>={imported:"Importato",duplicate:"Duplicato",review:"Da verificare",blocked:"Bloccato"};
const reasonsIt:Record<string,string>={imported:"Sessione registrata",duplicate:"Sessione già presente",manual_turn_review:"Possibile turno manuale già contabilizzato: confrontare le attività prima di importare",historical_hours_review:"Verificare storico montaggi e revisioni",duplicate_conflict:"Verificare sessione equivalente o destinazione",routing_review:"Verificare associazione logger e vettura",canonical_invalid:"Identità file non valida",payload_invalid:"Dati o politica di importazione non validi"};
const labelsEn:Record<string,string>={imported:"Imported",duplicate:"Duplicate",review:"Review required",blocked:"Blocked"};
const reasonsEn:Record<string,string>={imported:"Session recorded",duplicate:"Session already exists",manual_turn_review:"Potentially already-accounted manual turn: compare activities before importing",historical_hours_review:"Check mount and maintenance history",duplicate_conflict:"Check equivalent session or target",routing_review:"Check logger and vehicle mapping",canonical_invalid:"Invalid file identity",payload_invalid:"Invalid data or import policy"};
function fmt(value:string,language:string){return Number.isFinite(Date.parse(value))?new Intl.DateTimeFormat(language==="it"?"it-IT":"en-GB",{dateStyle:"short",timeStyle:"short"}).format(new Date(value)):"—";}
function ReviewPreview({value}:{value:unknown}){
 const {language}=useLanguage();
 const l=(it:string,en:string)=>language==="it"?it:en;
 if(!value||typeof value!=="object")return <p className="text-xs text-neutral-500">{l("Anteprima non disponibile per questo tentativo.","Preview unavailable for this attempt.")}</p>;
 const v=value as Record<string,unknown>;
 if(v.schema!=="manual_review_snapshot_v1"||v.can_apply!==false||!Array.isArray(v.candidates))return <p className="text-xs text-neutral-500">{l("Anteprima non valida.","Invalid preview.")}</p>;
 const numeric=(n:unknown)=>typeof n==="number"&&Number.isFinite(n)?n:null;
 const hours=(n:unknown)=>numeric(n)?.toFixed(6)??"—";
 return <details className="mt-2 rounded-lg border border-neutral-200 p-2 dark:border-neutral-700">
  <summary className="cursor-pointer font-semibold">{l("Confronta turni e ore","Compare turns and hours")}</summary>
  <div className="mt-2 space-y-2">
   <p>{l("Motore: ","Engine: ")}{numeric(v.engine_seconds)??"—"} s · {l("Pista: ","Track: ")}{numeric(v.track_seconds)??"—"} s · {l("Giri: ","Laps: ")}{numeric(v.laps_count)??"—"}</p>
   <p className="break-all text-neutral-500">{l("Vettura: ","Car: ")}{typeof v.car_id==="string"?v.car_id:"—"}</p>
   {v.candidate_limit_exceeded===true&&<p role="alert">{l("Più di 20 turni compatibili: confronto parziale.","More than 20 matching turns: partial comparison.")}</p>}
   {v.candidates.slice(0,20).map((item:unknown,index:number)=>{
    if(!item||typeof item!=="object")return null;
    const c=item as Record<string,unknown>;
    return <div key={typeof c.turn_id==="string"?c.turn_id:index} className="rounded border border-neutral-200 p-2 dark:border-neutral-700">
      <b>{l("Turno manuale ","Manual turn ")}{index+1}</b><div className="break-all text-neutral-500">{typeof c.turn_id==="string"?c.turn_id:"—"}</div>
      <div>{l("Registrazione: ","Recorded: ")}{typeof c.recorded_at==="string"?fmt(c.recorded_at,language):"—"}</div>
      <div>{l("Manuale: ","Manual: ")}{numeric(c.manual_minutes)??"—"} min · {hours(c.manual_hours)} h</div>
      <div>Logger: {hours(c.logger_hours)} h</div>
      <div className="font-bold">{l("Differenza teorica: ","Theoretical difference: ")}{hours(c.theoretical_delta_hours)} h</div>
    </div>;
   })}
   <p className="text-amber-700 dark:text-amber-300">{l("Fotografia del tentativo, non dati aggiornati in tempo reale. La rettifica richiede verifica del server e autorizzazione esplicita.","Attempt snapshot, not live data. Correction requires server verification and explicit approval.")}</p>
  </div>
 </details>;
}
function singleCandidate(value:unknown):string|null {
 if(!value||typeof value!=="object")return null;
 const v=value as Record<string,unknown>;
 if(v.schema!=="manual_review_snapshot_v1"||v.can_apply!==false||v.candidate_limit_exceeded!==false||!Array.isArray(v.candidates)||v.candidates.length!==1)return null;
 const c=v.candidates[0];return c&&typeof c.turn_id==="string"&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(c.turn_id)?c.turn_id:null;
}
export default function ImportAttempts(props:{teamId:string;canAuthorizeReconciliation?:boolean}){
 return <ImportAttemptsPanel key={props.teamId} {...props}/>;
}
function ImportAttemptsPanel({teamId,canAuthorizeReconciliation=false}:{teamId:string;canAuthorizeReconciliation?:boolean}){
 const {language}=useLanguage();
 const l=(it:string,en:string)=>language==="it"?it:en;
 const labels=language==="it"?labelsIt:labelsEn;
 const reasons=language==="it"?reasonsIt:reasonsEn;
 const [selected,setSelected]=useState<string|null>(null);
 const [snapshot,setSnapshot]=useState<{teamId:string;rows:Attempt[]}|null>(null);
 const [loading,setLoading]=useState(true);
 const [error,setError]=useState(false);
 const [filter,setFilter]=useState("all");
 const [search,setSearch]=useState("");
 const generation=useRef(0);
 const load=useCallback(async()=>{
  const request=++generation.current;setLoading(true);setError(false);
  try{
   const r=await supabase.from("connected_bridge_import_attempts").select("id,bridge_id,source_sha256,external_batch_id,session_started_at,outcome,reason_code,session_id,recorded_at,review_snapshot").eq("team_id",teamId).order("recorded_at",{ascending:false}).limit(100);
   if(r.error)throw r.error;
   if(generation.current===request)setSnapshot({teamId,rows:(r.data||[]) as Attempt[]});
  }catch{if(generation.current===request)setError(true);}
  finally{if(generation.current===request)setLoading(false);}
 },[teamId]);
 useEffect(()=>{void load();return()=>{generation.current++;};},[load]);
 const ready=snapshot?.teamId===teamId;
 const rows=ready?snapshot.rows:[];
 const visible=rows.filter(r=>(filter==="all"||r.outcome===filter)&&[r.external_batch_id,r.source_sha256,r.reason_code,r.bridge_id,r.session_id||""].some(s=>s.toLowerCase().includes(search.trim().toLowerCase())));
 return <section className="mt-4 rounded-xl border border-neutral-200 p-4 dark:border-neutral-700">
  <div className="flex flex-wrap items-center justify-between gap-2"><div><h3 className="font-black">{l("Storico tentativi AiM","AiM import attempts")}</h3><p className="text-xs text-neutral-500">{l("Ultimi 100 esiti registrati dal server. I duplicati non aggiungono ore.","Latest 100 server-recorded outcomes. Duplicates do not add hours.")}</p></div><button disabled={loading} onClick={()=>void load()} className="rounded-lg border border-neutral-300 px-3 py-2 text-xs font-bold disabled:opacity-50 dark:border-neutral-700">{l("Aggiorna","Refresh")}</button></div>
  {error&&<p role="alert" className="mt-3 text-xs text-amber-700 dark:text-amber-300">{l("Storico non disponibile o non aggiornato. Verificare attivazione del registro e permessi. I dati eventualmente presenti sono dell'ultimo caricamento riuscito.","History unavailable or stale. Check journal activation and permissions. Displayed records, if any, are from the last successful load.")}</p>}
  <div className="my-3 grid grid-cols-2 gap-2 sm:grid-cols-4">{Object.entries(labels).map(([key,label])=><button key={key} type="button" aria-pressed={filter===key} onClick={()=>setFilter(filter===key?"all":key)} className="rounded-lg border border-neutral-200 p-2 text-left text-xs dark:border-neutral-700"><span className="block text-neutral-500">{label}</span><b className="text-lg">{ready?rows.filter(r=>r.outcome===key).length:"—"}</b></button>)}</div>
  <div className="mb-3 flex flex-wrap gap-2"><label className="flex-1 text-xs">{l("Cerca identificativo o motivo","Search identifier or reason")}<input value={search} onChange={e=>setSearch(e.target.value)} className="mt-1 block w-full rounded border border-neutral-300 bg-transparent p-2 dark:border-neutral-700"/></label><label className="text-xs">{l("Esito","Outcome")}<select value={filter} onChange={e=>setFilter(e.target.value)} className="mt-1 block rounded border border-neutral-300 bg-transparent p-2 dark:border-neutral-700"><option value="all">{l("Tutti","All")}</option>{Object.entries(labels).map(([key,label])=><option key={key} value={key}>{label}</option>)}</select></label></div>
  {loading&&!ready?<p className="text-xs text-neutral-500">{l("Caricamento…","Loading…")}</p>:!ready?<p className="text-xs text-neutral-500">{l("Nessun dato verificato.","No verified data.")}</p>:visible.length===0?<p className="text-xs text-neutral-500">{l("Nessun tentativo corrispondente.","No matching attempts.")}</p>:<div className="overflow-x-auto"><table className="min-w-full text-left text-xs"><thead className="text-neutral-500"><tr><th className="p-2">{l("Tentativo","Attempt")}</th><th className="p-2">{l("Sessione","Session")}</th><th className="p-2">{l("Esito / indicazione","Outcome / guidance")}</th></tr></thead><tbody>{visible.map(r=><tr key={r.id} className="border-t border-neutral-200 dark:border-neutral-800"><td className="p-2">{fmt(r.recorded_at,language)}<details><summary>{l("Identificativi","Identifiers")}</summary><div className="max-w-[250px] break-all">Bridge: {r.bridge_id}<br/>{l("File: ","File: ")}{r.source_sha256}<br/>Batch: {r.external_batch_id}</div></details></td><td className="p-2">{fmt(r.session_started_at,language)}{r.session_id&&<div className="max-w-[200px] break-all text-neutral-500">{r.session_id}</div>}</td><td className="p-2"><b>{labels[r.outcome]||l("Esito sconosciuto","Unknown outcome")}</b><div>{reasons[r.reason_code]||r.reason_code}</div>{r.reason_code==="manual_turn_review"&&<><ReviewPreview value={r.review_snapshot}/>{singleCandidate(r.review_snapshot)&&<><button type="button" disabled={loading||error} onClick={()=>setSelected(selected===r.id?null:r.id)} className="mt-2 rounded border px-2 py-1 font-semibold disabled:opacity-40">{selected===r.id?(language==="it"?"Chiudi":"Close"):(language==="it"?"Gestisci riconciliazione":"Manage reconciliation")}</button>{selected===r.id&&!loading&&!error&&<ReconciliationApproval key={r.id} teamId={teamId} attemptId={r.id} turnId={singleCandidate(r.review_snapshot)!} canAuthorize={canAuthorizeReconciliation}/>}</>}</>}</td></tr>)}</tbody></table></div>}
  <p className="mt-3 text-xs text-neutral-500">{l("Registro cronologico, non coda di anomalie ancora aperte. Non include rifiuti prima dell'autenticazione, errori di rete o controlli locali del Bridge. L'autorizzazione registra una decisione; soltanto un successivo tentativo valido del Bridge può rettificare le ore.","Chronological journal, not a queue of unresolved issues. Excludes pre-authentication rejections, network errors and local Bridge checks. Approval records a decision; only a subsequent valid Bridge attempt may correct hours.")}</p>
 </section>;
}
