\set ON_ERROR_STOP on
-- Independent manual/Bridge connections must serialize. Neither order may
-- produce two official hour allocations. Only disposable CI data.
insert into public.events(id,team_id,date,end_date) values
 ('00000000-0000-0000-0000-000000000821','00000000-0000-0000-0000-000000000001','2026-06-20','2026-06-20');
insert into public.event_cars values
 ('00000000-0000-0000-0000-000000000822','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000821','00000000-0000-0000-0000-000000000101');
create table public.ci_manual_race_baseline as
 select c.hours car_hours,m.hours motor_hours,cc.hours_used mount_hours
 from public.cars c,public.components m,public.car_components cc
 where c.id='00000000-0000-0000-0000-000000000101'
 and m.id='00000000-0000-0000-0000-000000000301'
 and cc.id='00000000-0000-0000-0000-000000000401';
create function public.ci_race_manual() returns text language plpgsql as $$
begin
 perform set_config('ci.actor','00000000-0000-0000-0000-000000000701',true);
 insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at)
 values('00000000-0000-0000-0000-000000000823','00000000-0000-0000-0000-000000000001',
 '00000000-0000-0000-0000-000000000822','turn',30,'2026-06-20 10:00:00+00');
 -- Keep the winning transaction open to widen the overlap window.
 perform pg_sleep(0.7);
 return 'manual_applied';
exception when raise_exception then
 if sqlerrm like 'Manual ledger review: sessione automatica%' then return 'manual_blocked';end if;
 raise;
end $$;
create function public.ci_race_bridge() returns text language plpgsql as $$
declare t timestamptz:='2026-06-20 10:00:00+00';h text:=repeat('7',64);r jsonb;
begin
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code'='manual_turn_review' then return 'bridge_blocked';end if;
 if r->'duplicate'='false'::jsonb then perform pg_sleep(0.7);return 'bridge_applied';end if;
 raise exception 'Unexpected bridge race result: %',r;
end $$;
create function public.ci_assert_manual_race() returns text language plpgsql as $$
declare b public.ci_manual_race_baseline%rowtype;v_manual integer;v_bridge integer;v_delta numeric;v_s uuid;
begin
 select * into b from public.ci_manual_race_baseline;
 select count(*) into v_manual from public.event_car_turns where id='00000000-0000-0000-0000-000000000823';
 select count(*) into v_bridge from public.connected_sessions where team_id='00000000-0000-0000-0000-000000000001' and started_at='2026-06-20 10:00:00+00';
 if v_manual+v_bridge<>1 then raise exception 'Concurrent manual/bridge duplicated or lost activity';end if;
 v_delta:=case when v_manual=1 then 0.5 else 300/3600.0 end;
 if abs((select hours from public.cars where id='00000000-0000-0000-0000-000000000101')-b.car_hours-v_delta)>0.000000001
 or abs((select hours from public.components where id='00000000-0000-0000-0000-000000000301')-b.motor_hours-v_delta)>0.000000001
 or abs((select hours_used from public.car_components where id='00000000-0000-0000-0000-000000000401')-b.mount_hours-v_delta)>0.000000001
 then raise exception 'Concurrent hours mismatch';end if;
 if v_manual=1 then
  if (select count(*) from public.manual_turn_hour_movements where turn_id='00000000-0000-0000-0000-000000000823')<>6
  or not exists(select 1 from public.connected_bridge_import_attempts where source_sha256=repeat('7',64) and reason_code='manual_turn_review')
  then raise exception 'Missing manual race audit';end if;
 else
  select id into v_s from public.connected_sessions where team_id='00000000-0000-0000-0000-000000000001' and started_at='2026-06-20 10:00:00+00';
  if (select count(*) from public.connected_hour_ledger where connected_session_id=v_s and reversed_at is null)<>1
  or exists(select 1 from public.manual_turn_hour_movements where turn_id='00000000-0000-0000-0000-000000000823')
  then raise exception 'Missing or duplicate Bridge race audit';end if;
 end if;
 return 'PASS independent manual and Bridge concurrent writes; one hours application';
end $$;
