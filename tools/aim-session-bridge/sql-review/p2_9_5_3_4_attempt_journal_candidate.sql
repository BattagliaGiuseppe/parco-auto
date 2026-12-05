-- REVIEW ONLY: load after dedup and historical hours candidates on isolated CI.
-- Journal is authoritative only for attempts executed by this wrapper.
create table public.connected_bridge_import_attempts (
 id uuid primary key default gen_random_uuid(),
 team_id uuid not null,
 bridge_id uuid not null,
 source_sha256 text not null check(source_sha256 ~ '^[0-9a-f]{64}$'),
 external_batch_id text not null check(char_length(external_batch_id) between 1 and 200),
 session_started_at timestamptz not null,
 outcome text not null check(outcome in ('imported','duplicate','review','blocked')),
 reason_code text not null,
 session_id uuid,
 batch_id uuid,
 review_snapshot jsonb,
 recorded_at timestamptz not null default clock_timestamp()
);
create index connected_bridge_import_attempts_team_time on public.connected_bridge_import_attempts(team_id,recorded_at desc);
alter table public.connected_bridge_import_attempts enable row level security;
revoke all on public.connected_bridge_import_attempts from public,anon,authenticated;
grant select on public.connected_bridge_import_attempts to authenticated;
create policy bridge_attempt_read on public.connected_bridge_import_attempts for select to authenticated using(public.has_team_permission(team_id,'devices.view'));

-- Rename the reviewed implementation; keep it private to the wrapper.
alter function public.ingest_connected_session_from_bridge(text,jsonb,text,jsonb) rename to ingest_connected_session_bridge_core;
revoke all on function public.ingest_connected_session_bridge_core(text,jsonb,text,jsonb) from public,anon,authenticated,service_role;

create function public.ingest_connected_session_from_bridge(p_bridge_key text,p_identity jsonb,p_external_batch_id text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path to 'public','extensions'
as $function$
declare
 k public.connected_bridge_keys%rowtype;
 b public.connected_bridges%rowtype;
 r jsonb;
 v_outcome text;
 v_reason text;
 v_message text;
 v_detail text;
 v_review_snapshot jsonb;
 v_started timestamptz;
 v_hash text;
 v_session uuid;
 v_batch uuid;
begin
 -- Derive tenant only from a valid Bridge credential, never from submitted data.
 if coalesce(char_length(p_bridge_key),0)<20 then raise exception 'Bridge Key non valida';end if;
 select * into k from public.connected_bridge_keys
 where key_hash=encode(extensions.digest(p_bridge_key,'sha256'),'hex') and revoked_at is null and (expires_at is null or expires_at>now())
 order by created_at desc limit 1 for update;
 if not found then raise exception 'Credenziale bridge non valida o revocata';end if;
 select * into b from public.connected_bridges where id=k.bridge_id and team_id=k.team_id for update;
 if not found or b.status<>'active' then raise exception 'Bridge non attivo';end if;
 if jsonb_typeof(p_identity) is distinct from 'object' then raise exception 'Identità routing non valida';end if;
 v_hash:=lower(coalesce(p_identity->>'file_sha256',''));
 if v_hash !~ '^[0-9a-f]{64}$' or coalesce(char_length(trim(p_external_batch_id)),0) not between 1 and 200 then raise exception 'Identità tentativo non valida';end if;
 if coalesce(p_identity->>'session_started_at','') !~ '(Z|[+-][0-9]{2}:[0-9]{2})$' then raise exception 'Timestamp tentativo non valido';end if;
 v_started:=(p_identity->>'session_started_at')::timestamptz;
 -- Inner exception block rolls back ALL official writes; outer journal survives.
 begin
   r:=public.ingest_connected_session_bridge_core(p_bridge_key,p_identity,p_external_batch_id,p_payload);
   if jsonb_typeof(r->'duplicate') is distinct from 'boolean' then raise exception 'Risposta ingest incompleta';end if;
   v_session:=(r->>'session_id')::uuid;
   v_batch:=(r->>'batch_id')::uuid;
   if not exists(select 1 from public.connected_sessions s join public.connected_ingest_batches i on i.id=s.ingest_batch_id and i.team_id=s.team_id where s.id=v_session and i.id=v_batch and s.team_id=k.team_id and i.status='processed') then
     raise exception 'Risposta ingest non confermata';
   end if;
   v_outcome:=case when (r->>'duplicate')::boolean then 'duplicate' else 'imported' end;
   v_reason:=v_outcome;
 exception when raise_exception then
   get stacked diagnostics v_message=message_text,v_detail=pg_exception_detail;
   v_session:=null;v_batch:=null;
   -- Only known business rejections are journaled; unexpected errors propagate.
   if v_message like 'Manual turn review:%' then
     v_outcome:='review';v_reason:='manual_turn_review';
     -- Evidence is server-generated, never taken from a client-supplied snapshot.
     if coalesce(char_length(v_detail),0) between 2 and 32000 then
       begin
         v_review_snapshot:=v_detail::jsonb;
         if v_review_snapshot->>'schema' is distinct from 'manual_review_snapshot_v1'
           or jsonb_typeof(v_review_snapshot->'candidates') is distinct from 'array'
           or v_review_snapshot->'can_apply' is distinct from 'false'::jsonb
           or not exists(select 1 from public.cars c where c.id=(v_review_snapshot->>'car_id')::uuid and c.team_id=k.team_id)
         then v_review_snapshot:=null;
         end if;
       exception when invalid_text_representation then v_review_snapshot:=null;
       end;
     end if;
   elsif v_message like 'Historical hours review:%' then v_outcome:='review';v_reason:='historical_hours_review';
   elsif v_message like 'Routing conflict:%' then v_outcome:='review';v_reason:='duplicate_conflict';
   elsif v_message like 'Routing bridge non risolto:%' then v_outcome:='review';v_reason:='routing_review';
   elsif v_message='Identità canonica AiM non valida' then v_outcome:='blocked';v_reason:='canonical_invalid';
   elsif v_message like 'Production Import Policy non pronta%' or v_message like 'Metadata data AiM non validato%' then v_outcome:='blocked';v_reason:='payload_invalid';
   else raise;
   end if;
   r:=jsonb_build_object('error',v_message,'reason_code',v_reason,'import_rejected',true);
 end;
 insert into public.connected_bridge_import_attempts(team_id,bridge_id,source_sha256,external_batch_id,session_started_at,outcome,reason_code,session_id,batch_id,review_snapshot)
 values(k.team_id,b.id,v_hash,p_external_batch_id,v_started,v_outcome,v_reason,v_session,v_batch,v_review_snapshot);
 return r;
end;
$function$;
revoke all on function public.ingest_connected_session_from_bridge(text,jsonb,text,jsonb) from public;
grant execute on function public.ingest_connected_session_from_bridge(text,jsonb,text,jsonb) to anon,authenticated,service_role,postgres;
