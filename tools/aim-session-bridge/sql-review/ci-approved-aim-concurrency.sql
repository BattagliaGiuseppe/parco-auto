\set ON_ERROR_STOP on
-- Run after all preceding manual/Bridge tests.
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
create table public.ci_approved_race_baseline as
 select c.hours car_hours,m.hours motor_hours,cc.hours_used mount_hours
 from public.cars c,public.components m,public.car_components cc
 where c.id='00000000-0000-0000-0000-000000000101'
 and m.id='00000000-0000-0000-0000-000000000301'
 and cc.id='00000000-0000-0000-0000-000000000401';
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001';
 car uuid:='00000000-0000-0000-0000-000000000101';
 e uuid:='00000000-0000-0000-0000-000000000841';
 ec uuid:='00000000-0000-0000-0000-000000000842';
 tr uuid:='00000000-0000-0000-0000-000000000843';
 t timestamptz:='2026-06-21 10:00:00+00';
 h text:=repeat('9',64); r jsonb; j uuid;
begin
 insert into public.events(id,team_id,date,end_date) values(e,a,'2026-06-21','2026-06-21');
 insert into public.event_cars values(ec,a,e,car);
 insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at,notes)
 values(tr,a,ec,'turn',30,t,'concurrent approval');
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Missing review: %',r;end if;
 select id into j from public.connected_bridge_import_attempts where source_sha256=h and review_snapshot is not null;
 perform public.authorize_manual_aim_reconciliation(j,tr,'same session confirmed');
end $$;
create function public.ci_assert_approved_race() returns text language plpgsql as $$
declare b public.ci_approved_race_baseline%rowtype;
 tr uuid:='00000000-0000-0000-0000-000000000843';
 a uuid:='00000000-0000-0000-0000-000000000001';
 s uuid;
begin
 select * into b from public.ci_approved_race_baseline;
 select connected_session_id into s from public.event_car_turns where id=tr and team_id=a and hours_source='connected' and minutes=5 and laps=1 and notes='concurrent approval';
 if s is null then raise exception 'Original turn not reconciled';end if;
 if (select count(*) from public.connected_sessions where team_id=a and started_at='2026-06-21 10:00:00+00')<>1
 or (select count(*) from public.connected_hour_ledger where connected_session_id=s and reversed_at is null)<>1
 or (select count(*) from public.manual_turn_hour_reversals where turn_id=tr)<>1
 or (select count(*) from public.manual_aim_reconciliation_receipts where turn_id=tr and session_id=s)<>1
 or (select count(*) from public.connected_bridge_import_attempts where source_sha256=repeat('9',64) and outcome='imported')<>1
 or (select count(*) from public.connected_bridge_import_attempts where source_sha256=repeat('9',64) and outcome='duplicate')<>1
 then raise exception 'Concurrent approved retry produced duplicate accounting or missing audit';end if;
 if abs((select hours from public.cars where id='00000000-0000-0000-0000-000000000101')-b.car_hours-300/3600.0)>0.000000001
 or abs((select hours from public.components where id='00000000-0000-0000-0000-000000000301')-b.motor_hours-300/3600.0)>0.000000001
 or abs((select hours_used from public.car_components where id='00000000-0000-0000-0000-000000000401')-b.mount_hours-300/3600.0)>0.000000001
 then raise exception 'Concurrent approved retry wrong hour totals';end if;
 return 'PASS concurrent approved retries: one reversal, one official session, one receipt';
end $$;
