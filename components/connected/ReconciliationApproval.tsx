"use client";
import {useCallback,useEffect,useRef,useState} from "react";
import {supabase} from "@/lib/supabaseClient";
import {useLanguage} from "@/components/providers/LanguageProvider";

type Intent={id:string;created_at:string;reason:string};
type Receipt={intent_id:string;session_id:string;applied_at:string};
type Props={teamId:string;attemptId:string;turnId:string;canAuthorize:boolean};
export default function ReconciliationApproval(props:Props){
 // A change of tenant, attempt or turn must discard all local approval state.
 return <ApprovalPanel key={JSON.stringify([props.teamId,props.attemptId,props.turnId])} {...props}/>;
}
function ApprovalPanel({teamId,attemptId,turnId,canAuthorize}:Props){
 const {language,t}=useLanguage();
 const tr=(key:string,it:string,en:string)=>t("connectedDevices.reconciliation."+key,language==="it"?it:en);
 const [intent,setIntent]=useState<Intent|null>(null);
 const [receipt,setReceipt]=useState<Receipt|null>(null);
 const [loading,setLoading]=useState(true);
 const [available,setAvailable]=useState(false);
 const [saving,setSaving]=useState(false);
 const [reason,setReason]=useState("");
 const [confirmed,setConfirmed]=useState(false);
 const [error,setError]=useState("");
 const request=useRef(0);
 const submitting=useRef(false);
 const load=useCallback(async()=>{
  const id=++request.current;setLoading(true);setAvailable(false);
  try{
   const r=await supabase.from("manual_aim_reconciliation_intents").select("id,created_at,reason")
    .eq("team_id",teamId).eq("attempt_id",attemptId).eq("turn_id",turnId).order("created_at",{ascending:false}).limit(1);
   if(r.error)throw r.error;
   const next=(r.data?.[0]??null) as Intent|null;
   let applied:Receipt|null=null;
   if(next){
    const x=await supabase.from("manual_aim_reconciliation_receipts").select("intent_id,session_id,applied_at")
     .eq("team_id",teamId).eq("intent_id",next.id).maybeSingle();
    if(x.error)throw x.error;
    applied=x.data as Receipt|null;
   }
   if(id!==request.current)return;
   setIntent(next);setReceipt(applied);setAvailable(true);
  }catch{if(id===request.current){setIntent(null);setReceipt(null);}}
  finally{if(id===request.current)setLoading(false);}
 },[teamId,attemptId,turnId]);
 useEffect(()=>{void load();return()=>{request.current++;};},[load]);
 const [now,setNow]=useState(()=>Date.now());
 const expires=intent?Date.parse(intent.created_at)+86400000:0;
 useEffect(()=>{
  setNow(Date.now());
  if(!intent||receipt||!Number.isFinite(expires))return;
  const timer=setTimeout(()=>setNow(Date.now()),Math.max(1,Math.min(86400001,expires-Date.now()+10)));
  return ()=>clearTimeout(timer);
 },[intent,receipt,expires]);
 const invalidExpiry=!!intent&&!Number.isFinite(expires);
 const pending=!!intent&&!receipt&&!invalidExpiry&&expires>now;
 const eligible=available&&!loading&&!receipt&&!pending&&!invalidExpiry&&canAuthorize;
 const submit=async()=>{
  if(!eligible||!confirmed||!reason.trim()||reason.trim().length>500||submitting.current)return;
  submitting.current=true;setSaving(true);setError("");
  const id=request.current;
  try{
   const r=await supabase.rpc("authorize_manual_aim_reconciliation",{p_attempt:attemptId,p_turn:turnId,p_reason:reason.trim()});
   if(r.error||typeof r.data!=="string"||!r.data.trim())throw new Error(r.error?.message||"");
   if(id!==request.current)return;
   setReason("");setConfirmed(false);await load();
  }catch(e){if(id===request.current){
   setError(e instanceof Error&&e.message?e.message:tr("failed","Autorizzazione non confermata. Aggiorna lo stato prima di riprovare.","Approval not confirmed. Refresh status before retrying."));
   // An interrupted response may have committed; force a fresh server read.
   setAvailable(false);setConfirmed(false);
  }}
  finally{submitting.current=false;setSaving(false);}
 };
 const format=(value:number)=>Number.isFinite(value)?new Intl.DateTimeFormat(language==="it"?"it-IT":"en-GB",{dateStyle:"short",timeStyle:"short"}).format(new Date(value)):"—";
 return <div className="mt-2 space-y-2 rounded-lg border border-neutral-300 p-3 dark:border-neutral-700">
  <div className="flex items-center justify-between gap-2"><b>{tr("title","Autorizzazione riconciliazione","Reconciliation approval")}</b>
  <button type="button" disabled={loading||saving} onClick={()=>{setError("");void load();}} className="rounded border px-2 py-1 disabled:opacity-50">{tr("refresh","Aggiorna stato","Refresh status")}</button></div>
  {loading?<p>{tr("loading","Verifica in corso…","Checking status…")}</p>:(!available||invalidExpiry)?<p role="alert" className="text-amber-700 dark:text-amber-300">{tr("unavailable","Registro autorizzazioni non disponibile. Nessuna azione consentita.","Approval register unavailable. No action permitted.")}</p>:receipt?<div className="space-y-1 text-emerald-700 dark:text-emerald-300"><b>{tr("applied","Riconciliazione applicata","Reconciliation applied")}</b><p>{format(Date.parse(receipt.applied_at))}</p><p className="break-all">{tr("session","Sessione","Session")}: {receipt.session_id}</p></div>:pending?<div className="space-y-1"><b>{tr("pending","Autorizzata per questo tentativo","Approved for this attempt")}</b><p>{tr("waiting","In attesa di un nuovo tentativo del Bridge. Le ore non sono ancora rettificate.","Awaiting another Bridge attempt. Hours have not yet been corrected.")}</p><p>{tr("expiry","Scadenza","Expiry")}: {format(expires)}</p></div>:<>
   {intent&&<p>{tr("expired","Autorizzazione scaduta. È necessario un nuovo controllo.","Approval expired. A new review is required.")}</p>}
   {canAuthorize?<><p>{tr("explanation","Autorizza soltanto se hai verificato che il turno manuale e il file AiM rappresentano la stessa attività. Il server controllerà nuovamente tutti i dati e potrà rifiutare lo storno.","Approve only if the manual turn and AiM file represent the same activity. The server will recheck all data and may reject the reversal.")}</p>
   <label className="block">{tr("reason","Motivazione obbligatoria","Required reason")}<textarea value={reason} onChange={e=>setReason(e.target.value)} maxLength={500} rows={2} disabled={saving} className="mt-1 block w-full rounded border border-neutral-300 bg-transparent p-2 dark:border-neutral-700"/></label>
   <label className="flex items-start gap-2"><input type="checkbox" checked={confirmed} disabled={saving} onChange={e=>setConfirmed(e.target.checked)}/><span>{tr("confirm","Confermo che si tratta dello stesso turno e autorizzo la sostituzione delle ore manuali con quelle AiM.","I confirm this is the same turn and approve replacing manual hours with AiM hours.")}</span></label>
   <button type="button" disabled={!eligible||saving||!confirmed||!reason.trim()} onClick={()=>void submit()} className="rounded-lg bg-neutral-900 px-3 py-2 font-bold text-white disabled:opacity-40 dark:bg-white dark:text-neutral-950">{saving?tr("saving","Registrazione…","Saving…"):tr("approve","Autorizza riconciliazione","Approve reconciliation")}</button>
   <p className="text-neutral-500">{tr("validity","Validità 24 ore. L'autorizzazione non modifica direttamente le ore.","Valid for 24 hours. Approval does not directly change hours.")}</p></>:<p>{tr("readOnly","Consultazione soltanto. Sono richiesti i permessi di modifica dispositivi ed eventi.","Read only. Device and event edit permissions are required.")}</p>}
  </>}
  {intent&&<p className="break-words text-neutral-500">{tr("recordedReason","Motivazione registrata","Recorded reason")}: {intent.reason}</p>}
  {error&&<p role="alert" className="break-words text-red-700 dark:text-red-300">{error}</p>}
 </div>;
}
