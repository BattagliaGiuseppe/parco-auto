\set ON_ERROR_STOP on
-- Run after the successful end-to-end reconciliation. No production data.
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001';
 car uuid:='00000000-0000-0000-0000-000000000101';
 tr uuid:='00000000-0000-0000-0000-000000000813';
 e uuid:='00000000-0000-0000-0000-000000000831';
 ec uuid:='00000000-0000-0000-0000-000000000832';
 m uuid:='00000000-0000-0000-0000-000000000833';
 zero_turn uuid:='00000000-0000-0000-0000-000000000834';
 t timestamptz:='2026-06-19 10:00:00+00';
 h text:=repeat('8',64); r jsonb; j uuid; i uuid; s uuid; n bigint;
 baseline numeric; after_edit numeric; v_original jsonb; v_note text;
begin
 select connected_session_id into s from public.event_car_turns where id=tr;
 if s is null then raise exception 'Missing prior reconciled turn';end if;
 select hours into baseline from public.cars where id=car;
 select to_jsonb(x) into v_original from public.event_car_turns x where x.id=tr;
 begin
  update public.event_car_turns set minutes=minutes+1 where id=tr;
  raise exception 'Official duration changed';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: cambio origine%' then raise;end if;
 end;
 begin
  update public.event_car_turns set laps=99 where id=tr;
  raise exception 'Official laps changed';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: dati automatici%' then raise;end if;
 end;
 begin
  update public.event_car_turns set connected_session_id=null where id=tr;
  raise exception 'Official link removed';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: cambio origine%' then raise;end if;
 end;
 begin
  delete from public.event_car_turns where id=tr;
  raise exception 'Official turn deleted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: turno automatico protetto%' then raise;end if;
 end;
 if (select to_jsonb(x) from public.event_car_turns x where x.id=tr) is distinct from v_original
  or (select hours from public.cars where id=car) is distinct from baseline
 then raise exception 'Protected turn or counters changed';end if;
 -- Operational annotations are still editable.
 update public.event_car_turns set notes='engineering annotation' where id=tr;
 select notes into v_note from public.event_car_turns where id=tr;
 if v_note is distinct from 'engineering annotation' or (select hours from public.cars where id=car) is distinct from baseline
 then raise exception 'Annotation unexpectedly blocked or counted';end if;
 insert into public.events(id,team_id,date,end_date) values(e,a,'2026-06-19','2026-06-19');
 insert into public.event_cars values(ec,a,e,car);
 begin
  insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at)
  values(gen_random_uuid(),a,ec,'connected',0,t);
  raise exception 'Forged automatic turn accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: collegamento automatico%' then raise;end if;
 end;
 begin
  insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at,connected_session_id)
  values(gen_random_uuid(),a,ec,'connected',5,t,s);
  raise exception 'Duplicate automatic link accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: collegamento automatico%' then raise;end if;
 end;
 insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at) values(zero_turn,a,ec,'turn',0,t);
 begin
  update public.event_car_turns set hours_source='connected',connected_session_id=s where id=zero_turn;
  raise exception 'Zero-minute bypass accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: cambio origine%' then raise;end if;
 end;
 insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at) values(m,a,ec,'turn',30,t);
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Expected original manual review: %',r;end if;
 select id into j from public.connected_bridge_import_attempts where source_sha256=h and review_snapshot is not null;
 i:=public.authorize_manual_aim_reconciliation(j,m,'same activity verified');
 update public.event_car_turns set minutes=35 where id=m;
 select hours into after_edit from public.cars where id=car;
 select count(*) into n from public.connected_sessions;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review'
 or (select count(*) from public.connected_sessions)<>n
 or (select hours from public.cars where id=car) is distinct from after_edit
 or exists(select 1 from public.manual_aim_reconciliation_receipts where intent_id=i)
 then raise exception 'Stale approval applied after manual edit: %',r;end if;
 -- Even restoring the old minutes creates a distinct ledger operation.
 update public.event_car_turns set minutes=30 where id=m;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review'
 or exists(select 1 from public.manual_aim_reconciliation_receipts where intent_id=i)
 then raise exception 'Stale approval replayed after matching minutes restored: %',r;end if;
 begin
  perform public.authorize_manual_aim_reconciliation(j,m,'obsolete snapshot');
  raise exception 'Stale snapshot authorized again';
 exception when raise_exception then
  if sqlerrm not like 'Reconciliation review: tentativo precedente%' then raise;end if;
 end;
 -- A new attempt, recorded after the edit, can be independently approved.
 select id into j from public.connected_bridge_import_attempts where source_sha256=h
 and review_snapshot is not null order by recorded_at desc,id desc limit 1;
 if public.authorize_manual_aim_reconciliation(j,m,'fresh review after edit') is null then
  raise exception 'Fresh review not authorizable';end if;

end $$;
select 'PASS protected official turns, annotations, forged links, zero-minute bypass, stale approvals' as result;

-- Production has this partial unique index. Reproduce it in CI.
create unique index ci_event_car_turns_connected_session_uidx
 on public.event_car_turns(connected_session_id) where connected_session_id is not null;
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001';
 car uuid:='00000000-0000-0000-0000-000000000101';
 e uuid:='00000000-0000-0000-0000-000000000851';
 ec uuid:='00000000-0000-0000-0000-000000000852';
 tr uuid:='00000000-0000-0000-0000-000000000853';
 t timestamptz:='2026-06-22 10:00:00+00';
 h text:=encode(extensions.digest('ci-normal-official-projection-2026-06-22','sha256'),'hex'); r jsonb; s uuid; baseline numeric;
begin
 insert into public.events(id,team_id,date,end_date) values(e,a,'2026-06-22','2026-06-22');
 insert into public.event_cars values(ec,a,e,car);
 -- Ordinary official ingestion still works without manual approval.
 -- The CI resolver stub does not create its turn; exercise the exact insert
 -- the real reconciliation function would perform, with real session identity.
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'false' then raise exception 'Ordinary import regression: %',r;end if;
 s:=(r->>'session_id')::uuid;
 select hours into baseline from public.cars where id=car;
 insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at,connected_session_id,laps)
 values(tr,a,ec,'connected',5,t,s,1);
 update public.connected_sessions set event_car_turn_id=tr where id=s;
 if (select hours from public.cars where id=car) is distinct from baseline
 or exists(select 1 from public.manual_turn_hour_movements where turn_id=tr)
 then raise exception 'Ordinary automatic turn counted twice';end if;
end $$;
select 'PASS ordinary official turn insertion without double hours' as result;
