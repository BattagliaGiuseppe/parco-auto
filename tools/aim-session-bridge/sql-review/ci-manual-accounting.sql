\set ON_ERROR_STOP on
-- Disposable fixture only: auth.uid() derives a test actor, not a real JWT.
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
 select nullif(current_setting('ci.actor',true),'')::uuid
$$;
\ir p2_9_5_3_4_manual_ledger_candidate.sql
\ir p2_9_5_3_4_manual_accounting_candidate.sql
create trigger ci_manual_accounting after insert or update or delete on public.event_car_turns
 for each row execute function public.trg_sync_turn_hours_to_assets();
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001';
 b uuid:='00000000-0000-0000-0000-000000000002';
 car uuid:='00000000-0000-0000-0000-000000000101';
 e uuid:='00000000-0000-0000-0000-000000000711';
 ec uuid:='00000000-0000-0000-0000-000000000712';
 tr uuid:='00000000-0000-0000-0000-000000000713';
 motor uuid:='00000000-0000-0000-0000-000000000301';
 replacement uuid:='00000000-0000-0000-0000-000000000302';
 mount uuid:='00000000-0000-0000-0000-000000000401';
 t timestamptz:='2026-06-17 10:00:00+00';
 old_car numeric;old_motor numeric;old_mount numeric;old_replacement numeric;
 h text:=repeat('5',64);r jsonb;
begin
 insert into public.events values(e,a,'2026-06-17','2026-06-17');
 insert into public.event_cars values(ec,a,e,car);
 select hours into old_car from public.cars where id=car;
 select hours into old_motor from public.components where id=motor;
 select hours into old_replacement from public.components where id=replacement;
 select hours_used into old_mount from public.car_components where id=mount;
 insert into public.event_car_turns values(tr,a,ec,null,'turn',30,t);
 if (select count(*) from public.manual_turn_hour_movements where turn_id=tr)<>6 then raise exception 'Missing manual movements';end if;
 if (select count(distinct operation_id) from public.manual_turn_hour_movements where turn_id=tr)<>1 then raise exception 'Operation not atomic';end if;
 if exists(select 1 from public.manual_turn_hour_movements where turn_id=tr and (team_id<>a or actor_user_id is distinct from auth.uid() or abs(after_value-coalesce(before_value,0)-0.5)>0.000000001)) then raise exception 'Wrong movement delta or attribution';end if;
 if (select hours from public.cars where id=car) is distinct from old_car+0.5 or (select hours from public.components where id=motor) is distinct from old_motor+0.5 or (select hours_used from public.car_components where id=mount) is distinct from old_mount+0.5 or (select hours from public.components where id=replacement) is distinct from old_replacement then raise exception 'Wrong historical manual attribution';end if;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Manual-first collision not blocked: %',r;end if;
 begin
  update public.event_car_turns set minutes=45 where id=tr;
  raise exception 'Counted edit accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: modifica%' then raise;end if;
 end;
 begin
  delete from public.event_car_turns where id=tr;
  raise exception 'Counted deletion accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: cancellazione%' then raise;end if;
 end;
 begin
  insert into public.event_car_turns values(gen_random_uuid(),b,ec,null,'turn',30,t);
  raise exception 'Foreign event accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: vettura%' then raise;end if;
 end;
 begin
  insert into public.event_car_turns values(gen_random_uuid(),a,'00000000-0000-0000-0000-000000000611',null,'turn',30,'2026-06-15 09:00:00+00');
  raise exception 'Automatic-first collision accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: sessione automatica%' then raise;end if;
 end;
 update public.components set last_maintenance_date='2026-06-18' where id=motor;
 begin
  insert into public.event_car_turns values(gen_random_uuid(),a,ec,null,'turn',30,t);
  raise exception 'Post-maintenance insertion accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: revisione%' then raise;end if;
 end;
 update public.components set last_maintenance_date='2026-05-23' where id=motor;
 if (select count(*) from public.manual_turn_hour_movements)<>6 or (select hours from public.cars where id=car) is distinct from old_car+0.5 or (select hours_used from public.car_components where id=mount) is distinct from old_mount+0.5 then raise exception 'Rejected operations changed ledger or counters';end if;
 if has_table_privilege('authenticated','public.manual_turn_hour_movements','insert') or has_table_privilege('authenticated','public.manual_turn_hour_movements','update') or has_table_privilege('authenticated','public.manual_turn_hour_movements','delete') or has_table_privilege('anon','public.manual_turn_hour_movements','select') then raise exception 'Ledger privileges too broad';end if;
end $$;
set role authenticated;
select set_config('ci.allowed_team','00000000-0000-0000-0000-000000000001',false);
do $$ begin if (select count(*) from public.manual_turn_hour_movements)<>6 then raise exception 'Team ledger unavailable';end if;end $$;
select set_config('ci.allowed_team','00000000-0000-0000-0000-000000000002',false);
do $$ begin if exists(select 1 from public.manual_turn_hour_movements) then raise exception 'Cross-team ledger leak';end if;end $$;
reset role;
select 'PASS manual ledger attribution, rollback, both collision orders and RLS' as result;
