-- REVIEW ONLY. Load after intent, reversal, and manual accounting candidates.
-- Called exclusively from the approved official ingest, after session insertion.
-- An error aborts the complete ingest, including the batch, laps and reversal.
create function public.apply_manual_aim_reconciliation(p_intent uuid,p_session uuid)
returns numeric language plpgsql security invoker set search_path=pg_catalog,public
as $$
declare
 i public.manual_aim_reconciliation_intents%rowtype;
 j public.connected_bridge_import_attempts%rowtype;
 s public.connected_sessions%rowtype;
 t public.event_car_turns%rowtype;
 ec public.event_cars%rowtype;
 e public.events%rowtype;
 v_rev uuid; v_hours numeric; v_event_session uuid; v_minutes integer; v_rows integer;
 v_candidate jsonb; v_avg numeric;
begin
 select * into i from public.manual_aim_reconciliation_intents where id=p_intent;
 if not found then raise exception 'Manual turn review: autorizzazione non valida';end if;
 perform pg_advisory_xact_lock(hashtextextended('mm-aim-ingest:'||i.team_id::text,0));
 select * into j from public.connected_bridge_import_attempts where id=i.attempt_id and team_id=i.team_id;
 select * into s from public.connected_sessions where id=p_session and team_id=i.team_id and car_id=i.car_id for update;
 if not found or j.id is null or j.outcome<>'review' or j.reason_code<>'manual_turn_review'
 or s.source is distinct from 'external_logger' or s.status is distinct from 'processed'
 or s.activity_type is distinct from 'track' or coalesce(s.engine_seconds,0)<=0
 or s.metadata->>'bridge_ingest' is distinct from 'true'
 or s.metadata->>'bridge_id' is distinct from j.bridge_id::text
 or s.metadata->>'source_file_sha256' is distinct from j.source_sha256
 or s.started_at is distinct from j.session_started_at
 or s.engine_seconds is distinct from (j.review_snapshot->>'engine_seconds')::numeric
 or s.track_seconds is distinct from (j.review_snapshot->>'track_seconds')::numeric
 or s.laps_count is distinct from (j.review_snapshot->>'laps_count')::integer
 or not exists(select 1 from public.connected_ingest_batches b where b.id=s.ingest_batch_id and b.team_id=i.team_id and b.external_batch_id=j.external_batch_id and b.status='received')
 or i.created_at<=clock_timestamp()-interval '24 hours'
 or not public.manual_aim_actor_permission(i.team_id,i.actor_user_id,'devices.edit')
 or not public.manual_aim_actor_permission(i.team_id,i.actor_user_id,'events.edit')
 or exists(select 1 from public.manual_aim_reconciliation_receipts r where r.intent_id=i.id or r.turn_id=i.turn_id or r.session_id=s.id)
 then raise exception 'Manual turn review: autorizzazione scaduta o sessione non corrispondente';end if;
 -- NOWAIT: manual editors can already hold the row while waiting for the team lock.
 begin
  select * into t from public.event_car_turns where id=i.turn_id and team_id=i.team_id for update nowait;
 exception when lock_not_available then raise exception 'Manual turn review: turno in modifica';end;
 v_candidate:=j.review_snapshot->'candidates'->0;
 if t.id is null or t.connected_session_id is not null or coalesce(t.hours_source,'turn')='connected'
 or t.minutes is null or t.minutes<=0
 or t.minutes::numeric is distinct from (v_candidate->>'manual_minutes')::numeric
 or t.recorded_at is distinct from (v_candidate->>'recorded_at')::timestamptz
 or t.id::text is distinct from v_candidate->>'turn_id'
 then raise exception 'Manual turn review: turno originale modificato';end if;
 select * into ec from public.event_cars where id=t.event_car_id and team_id=i.team_id and car_id=i.car_id;
 select * into e from public.events where id=ec.event_id and team_id=i.team_id;
 if e.id is null or e.id::text is distinct from v_candidate->>'event_id'
 or (s.detected_circuit_id is not null and e.circuit_id is not null and s.detected_circuit_id<>e.circuit_id)
 then raise exception 'Manual turn review: evento originale non corrispondente';end if;
 if not exists(select 1 from public.manual_turn_hour_movements m where m.operation_id=i.original_operation_id and m.team_id=i.team_id and m.turn_id=t.id and m.car_id=i.car_id)
 then raise exception 'Manual turn review: attribuzione originale non verificabile';end if;
 begin
  v_rev:=public.reverse_manual_turn_operation_for_actor(i.team_id,t.id,i.original_operation_id,i.reason,i.actor_user_id);
 exception when raise_exception then
  raise exception 'Manual turn review: storno non applicabile: %',sqlerrm;
 end;
 v_hours:=public.apply_connected_session_hours(s.id);
 if v_hours is null or v_hours<=0 then raise exception 'Manual turn review: ore logger non contabilizzate';end if;
 v_event_session:=t.event_session_id;
 if v_event_session is null then
  insert into public.event_sessions(team_id,event_id,name,session_type,starts_at,ends_at,notes,connected_session_id,source)
  values(i.team_id,e.id,'Turno AiM riconciliato','test',coalesce(s.track_entry_at,s.started_at),coalesce(s.track_exit_at,s.ended_at),'Riconciliazione manuale autorizzata',s.id,'connected')
  returning id into v_event_session;
 elsif not exists(select 1 from public.event_sessions es where es.id=v_event_session and es.team_id=i.team_id and es.event_id=e.id
  and (es.connected_session_id is null or es.connected_session_id=s.id)) then
  raise exception 'Manual turn review: sessione evento originale non valida';
 end if;
 insert into public.manual_aim_reconciliation_receipts(intent_id,team_id,turn_id,session_id,reversal_operation_id,original_turn)
 values(i.id,i.team_id,t.id,s.id,v_rev,to_jsonb(t));
 v_minutes:=greatest(1,round(coalesce(nullif(s.track_seconds,0),s.engine_seconds)/60.0)::integer);
 update public.event_car_turns set connected_session_id=s.id,hours_source='connected',minutes=v_minutes,
 laps=coalesce(s.laps_count,0),event_session_id=v_event_session
 where id=t.id and team_id=i.team_id and connected_session_id is null;
 get diagnostics v_rows=row_count;
 if v_rows<>1 then raise exception 'Manual turn review: conversione turno non riuscita';end if;
 select avg(lap_time_seconds) into v_avg from public.connected_session_laps where connected_session_id=s.id and team_id=i.team_id;
 insert into public.event_car_turn_metrics(team_id,turn_id,event_id,event_car_id,best_lap_ms,avg_lap_ms)
 values(i.team_id,t.id,e.id,ec.id,round(s.best_lap_seconds*1000)::integer,round(v_avg*1000)::integer)
 on conflict(turn_id) do update set best_lap_ms=excluded.best_lap_ms,avg_lap_ms=excluded.avg_lap_ms,updated_at=now();
 update public.connected_sessions set event_id=e.id,event_car_id=ec.id,event_session_id=v_event_session,event_car_turn_id=t.id,
 reconciliation_status='reconciled',reconciled_at=now(),reconciliation_message='Riconciliazione manuale autorizzata',
 day_group_key=to_char((s.started_at at time zone 'Europe/Rome')::date,'YYYY-MM-DD')||':'||coalesce(s.detected_circuit_id::text,e.circuit_id::text,md5(lower(trim(coalesce(s.track_name,'unknown')))))
 where id=s.id and team_id=i.team_id;
 return v_hours;
end;
$$;
revoke all on function public.apply_manual_aim_reconciliation(uuid,uuid) from public,anon,authenticated,service_role;
