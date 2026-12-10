\set ON_ERROR_STOP on
-- Run after journal tests. Minimal events fixtures; actual reviewed ingest and hours functions.
do $$
declare
 t timestamptz:='2026-06-15 09:00:00+00';
 h text:=repeat('4',64);
 a uuid:='00000000-0000-0000-0000-000000000001';
 b uuid:='00000000-0000-0000-0000-000000000002';
 car uuid:='00000000-0000-0000-0000-000000000101';
 other_car uuid:='00000000-0000-0000-0000-000000000102';
 foreign_car uuid:='00000000-0000-0000-0000-000000000201';
 e uuid:='00000000-0000-0000-0000-000000000601';
 f uuid:='00000000-0000-0000-0000-000000000602';
 ec uuid:='00000000-0000-0000-0000-000000000611';
 oc uuid:='00000000-0000-0000-0000-000000000612';
 fc uuid:='00000000-0000-0000-0000-000000000613';
 turn uuid:='00000000-0000-0000-0000-000000000621';
 r jsonb; n bigint; batches bigint; ledgers bigint; old_hours numeric; old_components jsonb;
begin
 insert into public.events values(e,a,'2026-06-15','2026-06-16'),(f,b,'2026-06-15','2026-06-16');
 insert into public.event_cars values(ec,a,e,car),(oc,a,e,other_car),(fc,b,f,foreign_car);
 insert into public.event_car_turns values(turn,a,ec,null,'turn',30,'2026-06-16 19:00:00+00');
 -- A manual record may be entered the following day during the same event.
 select count(*) into n from public.connected_sessions;
 select count(*) into batches from public.connected_ingest_batches;
 select count(*) into ledgers from public.connected_hour_ledger;
 select hours into old_hours from public.cars where id=car;
 select jsonb_agg(to_jsonb(c) order by c.id) into old_components from public.components c;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Expected manual turn review: %',r;end if;
 if (select count(*) from public.connected_sessions)<>n or (select count(*) from public.connected_ingest_batches)<>batches or (select count(*) from public.connected_hour_ledger)<>ledgers or (select hours from public.cars where id=car) is distinct from old_hours or (select jsonb_agg(to_jsonb(c) order by c.id) from public.components c) is distinct from old_components then raise exception 'Manual turn rejection changed official counters';end if;
 if not exists(select 1 from public.event_car_turns where id=turn and minutes=30 and hours_source='turn' and connected_session_id is null) then raise exception 'Original manual turn changed';end if;
 if not exists(select 1 from public.connected_bridge_import_attempts where team_id=a and reason_code='manual_turn_review' and outcome='review' and session_id is null) then raise exception 'Missing manual turn journal';end if;
 if not exists(select 1 from public.connected_bridge_import_attempts j where j.team_id=a and j.reason_code='manual_turn_review'
   and j.review_snapshot->>'schema'='manual_review_snapshot_v1'
   and j.review_snapshot->>'car_id'=car::text
   and j.review_snapshot->'can_apply'='false'::jsonb
   and jsonb_array_length(j.review_snapshot->'candidates')=1
   and j.review_snapshot#>>'{candidates,0,turn_id}'=turn::text
   and (j.review_snapshot#>>'{candidates,0,manual_hours}')::numeric=0.5
   and abs((j.review_snapshot#>>'{candidates,0,theoretical_delta_hours}')::numeric-(300.0-1800.0)/3600.0)<0.000000001
 ) then raise exception 'Missing or incorrect comparison snapshot';end if;
 -- An exact, already imported AiM duplicate is not confused with a manual turn.
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity('2026-06-14 16:00:00+00',repeat('1',64)),'aim-xrk:'||repeat('1',64),public.ci_payload('2026-06-14 16:00:00+00',repeat('1',64),repeat('1',64)));
 if r->>'duplicate' is distinct from 'true' then raise exception 'Existing duplicate no longer recognized';end if;
 -- Move the synthetic manual turn to another car; an unrelated team also has a manual turn.
 update public.event_car_turns set event_car_id=oc where id=turn;
 insert into public.event_car_turns values(gen_random_uuid(),b,fc,null,'turn',30,t);
 insert into public.event_car_turns values(gen_random_uuid(),a,ec,null,'turn',0,t);
 insert into public.event_car_turns values(gen_random_uuid(),a,ec,null,'connected',30,t);
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'false' then raise exception 'Unrelated turns blocked valid import: %',r;end if;
 if (select count(*) from public.connected_sessions)<>n+1 or (select count(*) from public.connected_hour_ledger)<>ledgers+1 then raise exception 'Wrong final session or ledger count';end if;
end $$;
select 'PASS manual turn guard, durable review, unchanged counters, other car/team exclusion' as result;
