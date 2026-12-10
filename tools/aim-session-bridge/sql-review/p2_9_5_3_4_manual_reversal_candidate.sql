-- REVIEW ONLY. Exact, conservative reversal of one original manual operation.
-- Internal helper, deliberately not exposed to clients. Caller must lock turn,
-- verify permissions and perform the associated turn mutation in same transaction.
create table public.manual_turn_hour_reversals(
 id uuid primary key default gen_random_uuid(),
 team_id uuid not null,turn_id uuid not null,car_id uuid not null,
 original_operation_id uuid not null unique,
 reversal_operation_id uuid not null unique,
 actor_user_id uuid not null,reason text not null check(length(trim(reason)) between 1 and 500),
 recorded_at timestamptz not null default clock_timestamp()
);
alter table public.manual_turn_hour_reversals enable row level security;
revoke all on public.manual_turn_hour_reversals from public,anon,authenticated;
grant select on public.manual_turn_hour_reversals to authenticated;
create policy manual_reversal_read on public.manual_turn_hour_reversals for select to authenticated
 using(public.has_team_permission(team_id,'devices.view'));

create function public.reverse_manual_turn_operation_for_actor(p_team uuid,p_turn uuid,p_operation uuid,p_reason text,p_actor uuid)
returns uuid language plpgsql security invoker set search_path=pg_catalog,public
as $$
declare
 m record; v_car uuid; v_actor uuid:=p_actor; v_op uuid:=gen_random_uuid();
 v_current numeric; v_new numeric; v_rows integer; v_count integer; v_time timestamptz;
begin
 if v_actor is null or coalesce(length(trim(p_reason)),0) not between 1 and 500 then
  raise exception 'Manual reversal review: identità o motivazione mancante';
 end if;
 perform pg_advisory_xact_lock(hashtextextended('mm-aim-ingest:'||p_team::text,0));
 select count(*),min(recorded_at) into v_count,v_time from public.manual_turn_hour_movements
 where team_id=p_team and turn_id=p_turn and operation_id=p_operation;
 if v_count<2 then raise exception 'Manual reversal review: attribuzione originale mancante';end if;
 select car_id into v_car from public.manual_turn_hour_movements
 where team_id=p_team and turn_id=p_turn and operation_id=p_operation limit 1;
 if exists(select 1 from public.manual_turn_hour_movements where operation_id=p_operation and
 (team_id<>p_team or turn_id<>p_turn or car_id<>v_car))
 or exists(select 1 from public.manual_turn_hour_reversals where original_operation_id=p_operation or reversal_operation_id=p_operation)
 then raise exception 'Manual reversal review: operazione non valida o già stornata';end if;
 perform 1 from public.cars where id=v_car and team_id=p_team for update;
 if not found then raise exception 'Manual reversal review: vettura non valida';end if;
 -- Fail closed if ANY original target has changed since the accounting operation.
 -- This conservative rule avoids undoing a later maintenance reset or unrelated work.
 for m in select * from public.manual_turn_hour_movements
  where team_id=p_team and turn_id=p_turn and operation_id=p_operation
  order by target_kind,target_id,counter_name
 loop
  if m.before_value is null or m.before_value<0 or m.after_value<m.before_value then
   raise exception 'Manual reversal review: valore originale non verificabile';end if;
  if m.target_kind='car' then
   select case m.counter_name when 'hours' then hours else total_hours end into v_current
    from public.cars where id=m.target_id and team_id=p_team for update;
  elsif m.target_kind='mount' then
   select hours_used into v_current from public.car_components
    where id=m.target_id and team_id=p_team and car_id=v_car for update;
  elsif m.target_kind='component' then
   select case m.counter_name when 'hours' then hours when 'life_hours' then life_hours else work_hours end
    into v_current from public.components where id=m.target_id and team_id=p_team
    and (last_maintenance_date is null or last_maintenance_date<(v_time at time zone 'Europe/Rome')::date) for update;
  else raise exception 'Manual reversal review: destinazione non valida';end if;
  if not found or v_current is distinct from m.after_value then
   raise exception 'Manual reversal review: contatore modificato dopo attribuzione originale';end if;
  v_new:=m.before_value;
  if m.target_kind='car' then
   update public.cars set hours=case when m.counter_name='hours' then v_new else hours end,
    total_hours=case when m.counter_name='total_hours' then v_new else total_hours end
    where id=m.target_id and team_id=p_team;
  elsif m.target_kind='mount' then
   update public.car_components set hours_used=v_new where id=m.target_id and team_id=p_team and car_id=v_car;
  else
   update public.components set hours=case when m.counter_name='hours' then v_new else hours end,
    life_hours=case when m.counter_name='life_hours' then v_new else life_hours end,
    work_hours=case when m.counter_name='work_hours' then v_new else work_hours end
    where id=m.target_id and team_id=p_team;
  end if;
  get diagnostics v_rows=row_count;
  if v_rows<>1 then raise exception 'Manual reversal review: destinazione non aggiornata';end if;
  insert into public.manual_turn_hour_movements(team_id,turn_id,car_id,actor_user_id,operation_id,target_kind,target_id,counter_name,before_value,after_value)
   values(p_team,p_turn,v_car,v_actor,v_op,m.target_kind,m.target_id,m.counter_name,v_current,v_new);
 end loop;
 insert into public.manual_turn_hour_reversals(team_id,turn_id,car_id,original_operation_id,reversal_operation_id,actor_user_id,reason)
 values(p_team,p_turn,v_car,p_operation,v_op,v_actor,trim(p_reason));
 return v_op;
end;
$$;
revoke all on function public.reverse_manual_turn_operation_for_actor(uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;

-- Only trusted callers can supply an actor, and the approval consumer rechecks permissions.
create function public.reverse_manual_turn_operation(p_team uuid,p_turn uuid,p_operation uuid,p_reason text)
returns uuid language sql security invoker set search_path=pg_catalog,public
as $wrapper$ select public.reverse_manual_turn_operation_for_actor(p_team,p_turn,p_operation,p_reason,auth.uid()) $wrapper$;
revoke all on function public.reverse_manual_turn_operation(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
