"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { supabase } from "@/lib/supabaseClient";
import ImportAttempts from "./ImportAttempts";

type Batch = {id:string; external_batch_id:string; status:string; received_at:string; processed_at:string|null};
type Session = {id:string; ingest_batch_id:string; car_id:string; started_at:string; track_name:string|null; engine_seconds:number|null; laps_count:number|null; status:string; reconciliation_status:string|null};
type Row = {batch:Batch; sessions:Session[]};
type Filter = "all"|"confirmed"|"review";
function date(value:string|null) {
  return value && Number.isFinite(Date.parse(value)) ? new Intl.DateTimeFormat("it-IT",{dateStyle:"short",timeStyle:"short"}).format(new Date(value)) : "—";
}
function confirmed(row:Row) {
  return row.batch.status==="processed" && row.sessions.length===1 && row.sessions[0].status==="processed";
}
function status(row:Row) {
  if (row.sessions.length>1) return "Più sessioni per batch: verifica";
  if (!confirmed(row)) return "Batch "+row.batch.status+" · verifica";
  if (row.sessions[0].reconciliation_status==="reconciled") return "Importata · riconciliata";
  if (row.sessions[0].reconciliation_status==="not_applicable") return "Importata · nessun turno pista";
  return "Importata · attività da verificare";
}
export default function ImportHistory({teamId,cars,canAuthorizeReconciliation=false}:{teamId:string;cars:{id:string;name:string}[];canAuthorizeReconciliation?:boolean}) {
  const [snapshot,setSnapshot]=useState<{teamId:string;rows:Row[];at:string}|null>(null);
  const [loading,setLoading]=useState(true);
  const [error,setError]=useState(false);
  const [filter,setFilter]=useState<Filter>("all");
  const generation=useRef(0);
  const load=useCallback(async()=>{
    const request=++generation.current;
    setLoading(true);setError(false);
    try {
      // RLS enforces devices.view for this team independently of the client filter.
      const batches=await supabase.from("connected_ingest_batches").select("id,external_batch_id,status,received_at,processed_at").eq("team_id",teamId).like("external_batch_id","aim-xrk:%").order("received_at",{ascending:false}).limit(100);
      if(batches.error) throw batches.error;
      const records=(batches.data||[]) as Batch[];
      let sessions:Session[]=[];
      if(records.length){
        const result=await supabase.from("connected_sessions").select("id,ingest_batch_id,car_id,started_at,track_name,engine_seconds,laps_count,status,reconciliation_status").eq("team_id",teamId).in("ingest_batch_id",records.map(b=>b.id));
        if(result.error)throw result.error;
        sessions=(result.data||[]) as Session[];
      }
      if(request!==generation.current)return;
      setSnapshot({teamId,at:new Date().toISOString(),rows:records.map(batch=>({batch,sessions:sessions.filter(s=>s.ingest_batch_id===batch.id)}))});
    } catch {if(request===generation.current)setError(true);}
    finally{if(request===generation.current)setLoading(false);}
  },[teamId]);
  useEffect(()=>{void load();return()=>{generation.current++;};},[load]);
  const rows=snapshot?.teamId===teamId?snapshot.rows:[];
  const visible=rows.filter(r=>filter==="all"||(filter==="confirmed"?confirmed(r):!confirmed(r)||!["reconciled","not_applicable"].includes(r.sessions[0]?.reconciliation_status||"")));
  return <section className="mt-4 rounded-xl border border-neutral-200 p-4 dark:border-neutral-700">
    <div className="flex flex-wrap items-center justify-between gap-2">
      <div><h3 className="font-black">Registro importazioni AiM</h3><p className="text-xs text-neutral-500">Ultimi 100 batch ufficiali con identificativo AiM. Distinto dalle osservazioni di routing.</p></div>
      <button type="button" disabled={loading} onClick={()=>void load()} className="rounded-lg border border-neutral-300 px-3 py-2 text-xs font-bold disabled:opacity-50 dark:border-neutral-700">Aggiorna registro</button>
    </div>
    {error && <p role="alert" className="mt-3 text-xs text-red-700 dark:text-red-300">Registro non aggiornato. Eventuali righe si riferiscono all'ultimo caricamento riuscito.</p>}
    <div className="my-3 flex flex-wrap items-center gap-3 text-xs">
      <span>{snapshot?.teamId===teamId?date(snapshot.at):"Nessuna rilevazione"}</span>
      <b>{snapshot?.teamId===teamId?rows.filter(confirmed).length:"—"} batch con sessione confermata</b>
      <label>Mostra <select value={filter} onChange={e=>setFilter(e.target.value as Filter)} className="rounded border border-neutral-300 bg-transparent p-1 dark:border-neutral-700"><option value="all">Tutti</option><option value="confirmed">Confermati</option><option value="review">Da verificare</option></select></label>
    </div>
    {loading&&!snapshot?<p className="text-sm text-neutral-500">Caricamento…</p>:visible.length===0?<p className="text-sm text-neutral-500">{error?"Registro non disponibile.":"Nessun batch corrispondente."}</p>:
    <div className="overflow-x-auto"><table className="min-w-full text-left text-xs"><thead className="text-neutral-500"><tr><th className="p-2">Ricezione</th><th className="p-2">Sessione / vettura</th><th className="p-2">Giri / motore</th><th className="p-2">Esito</th></tr></thead><tbody>
      {visible.map(r=>{const s=r.sessions.length===1?r.sessions[0]:null;return <tr key={r.batch.id} className="border-t border-neutral-200 dark:border-neutral-800"><td className="p-2">{date(r.batch.received_at)}<details className="mt-1"><summary className="cursor-pointer">ID batch</summary><code className="block max-w-[240px] break-all">{r.batch.external_batch_id}</code></details></td><td className="p-2">{s?<><b>{s.track_name||"Circuito non rilevato"}</b><div>{date(s.started_at)} · {cars.find(c=>c.id===s.car_id)?.name||"Vettura non disponibile"}</div></>:"—"}</td><td className="p-2">{s?`${s.laps_count??"—"} giri · ${s.engine_seconds==null?"—":(Number(s.engine_seconds)/3600).toFixed(4)+" h"}`:"—"}</td><td className="p-2 font-semibold">{status(r)}</td></tr>;})}
    </tbody></table></div>}
    <p className="mt-3 text-xs text-neutral-500">Un batch confermato non certifica da solo la correttezza delle ore storiche. I tentativi sono mostrati separatamente nello storico sottostante.</p>
    <ImportAttempts key={teamId} teamId={teamId} canAuthorizeReconciliation={canAuthorizeReconciliation}/>
  </section>;
}
