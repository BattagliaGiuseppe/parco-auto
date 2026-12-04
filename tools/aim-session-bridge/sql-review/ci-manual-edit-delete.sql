\set ON_ERROR_STOP on
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
do $$
declare
 tr uuid:='00000000-0000-0000-0000-000000000713';
 car uuid:='00000000-0000-0000-0000-000000000101';
 motor uuid:='00000000-0000-0000-0000-000000000301';
 mount uuid:='00000000-0000-0000-0000-000000000401';
 before_car numeric;before_motor numeric;before_mount numeric;
begin
 select hours into before_car from public.cars where id=car;
 select hours into before_motor from public.components where id=motor;
 select hours_used into before_mount from public.car_components where id=mount;
 update public.event_car_turns set minutes=45 where id=tr;
 if (select minutes from public.event_car_turns where id=tr)<>45
 or (select hours from public.cars where id=car) is distinct from before_car+0.25
 or (select hours from public.components where id=motor) is distinct from before_motor+0.25
 or (select hours_used from public.car_components where id=mount) is distinct from before_mount+0.25
 or (select count(*) from public.manual_turn_hour_movements where turn_id=tr)<>18
 or (select count(*) from public.manual_turn_hour_reversals where turn_id=tr)<>1 then raise exception 'Edit accounting mismatch';end if;
 -- Fail after reversal: change target to an invalid event car. All effects roll back.
 begin
  update public.event_car_turns set event_car_id=gen_random_uuid() where id=tr;
  raise exception 'Invalid target accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: vettura%' then raise;end if;
 end;
 if (select hours from public.cars where id=car) is distinct from before_car+0.25
 or (select count(*) from public.manual_turn_hour_reversals where turn_id=tr)<>1
 or (select count(*) from public.manual_turn_hour_movements where turn_id=tr)<>18 then raise exception 'Edit rollback failed';end if;
 update public.event_car_turns set minutes=45 where id=tr;
 if (select count(*) from public.manual_turn_hour_movements where turn_id=tr)<>18 then raise exception 'Unchanged update duplicated movement';end if;
 delete from public.event_car_turns where id=tr;
 if exists(select 1 from public.event_car_turns where id=tr)
 or (select hours from public.cars where id=car) is distinct from before_car-0.5
 or (select hours from public.components where id=motor) is distinct from before_motor-0.5
 or (select hours_used from public.car_components where id=mount) is distinct from before_mount-0.5
 or (select count(*) from public.manual_turn_hour_movements where turn_id=tr)<>24
 or (select count(*) from public.manual_turn_hour_reversals where turn_id=tr)<>2 then raise exception 'Deletion accounting mismatch';end if;
 -- Legacy row lacks original evidence: must not be silently reversed.
 begin
  delete from public.event_car_turns where id='00000000-0000-0000-0000-000000000621';
  raise exception 'Legacy deletion accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual ledger review: attribuzione originale%' then raise;end if;
 end;
end $$;
select 'PASS manual edit and delete, audit retention, rollback and legacy guard' as result;
