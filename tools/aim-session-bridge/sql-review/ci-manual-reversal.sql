\set ON_ERROR_STOP on
\ir p2_9_5_3_4_manual_reversal_candidate.sql
-- Each psql invocation has a separate session; initialize the fixture actor here.
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001';
 b uuid:='00000000-0000-0000-0000-000000000002';
 tr uuid:='00000000-0000-0000-0000-000000000713';
 car uuid:='00000000-0000-0000-0000-000000000101';
 motor uuid:='00000000-0000-0000-0000-000000000301';
 op uuid; rev uuid; prior numeric; car_before numeric; motor_before numeric;
begin
 select operation_id into strict op from public.manual_turn_hour_movements where turn_id=tr and target_kind='car' and counter_name='hours';
 select hours into prior from public.components where id=motor;
 select hours into car_before from public.cars where id=car;
 update public.components set work_hours=work_hours+1 where id=motor;
 begin
  perform public.reverse_manual_turn_operation(a,tr,op,'CI changed counter');
  raise exception 'Changed counter accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual reversal review: contatore modificato%' then raise;end if;
 end;
 if (select count(*) from public.manual_turn_hour_movements)<>6 or exists(select 1 from public.manual_turn_hour_reversals) or (select hours from public.cars where id=car) is distinct from car_before or (select hours from public.components where id=motor) is distinct from prior then raise exception 'Partial reversal escaped rollback';end if;
 update public.components set work_hours=work_hours-1 where id=motor;
 begin
  perform public.reverse_manual_turn_operation(b,tr,op,'CI wrong team');
  raise exception 'Wrong team accepted';
 exception when raise_exception then
  if sqlerrm not like 'Manual reversal review: attribuzione originale%' then raise;end if;
 end;
 -- Exercise the internal helper in isolation, rolling back its effects afterwards:
 -- no actual turn deletion or update is wired at this stage.
 begin
  rev:=public.reverse_manual_turn_operation(a,tr,op,'CI reversal');
  if (select count(*) from public.manual_turn_hour_movements where operation_id=rev)<>6 then raise exception 'Missing reversal movements';end if;
  if exists(select 1 from public.manual_turn_hour_movements x join public.manual_turn_hour_movements y on y.operation_id=rev and y.target_kind=x.target_kind and y.target_id=x.target_id and y.counter_name=x.counter_name where x.operation_id=op and (x.before_value is distinct from y.after_value or x.after_value is distinct from y.before_value)) then raise exception 'Wrong reversal evidence';end if;
  if (select hours from public.cars where id=car) is distinct from car_before-0.5 or (select hours from public.components where id=motor) is distinct from prior-0.5 then raise exception 'Wrong reversed counters';end if;
  if not exists(select 1 from public.manual_turn_hour_reversals where original_operation_id=op and reversal_operation_id=rev and actor_user_id=auth.uid() and reason='CI reversal') then raise exception 'Missing audit';end if;
  begin
   perform public.reverse_manual_turn_operation(a,tr,op,'CI repeat');
   raise exception 'Repeat accepted';
  exception when raise_exception then
   if sqlerrm not like 'Manual reversal review: operazione non valida%' then raise;end if;
  end;
  raise exception 'CI rollback successful reversal';
 exception when raise_exception then
  if sqlerrm<>'CI rollback successful reversal' then raise;end if;
 end;
 if (select count(*) from public.manual_turn_hour_movements)<>6 or exists(select 1 from public.manual_turn_hour_reversals) or (select hours from public.cars where id=car) is distinct from car_before then raise exception 'Test rollback failed';end if;
 if has_function_privilege('authenticated','public.reverse_manual_turn_operation(uuid,uuid,uuid,text)','execute') or has_function_privilege('anon','public.reverse_manual_turn_operation(uuid,uuid,uuid,text)','execute') or has_table_privilege('authenticated','public.manual_turn_hour_reversals','insert') then raise exception 'Reversal exposed';end if;
end $$;
select 'PASS exact reversal, audit, duplicate protection, changed counter rollback, permissions' as result;
