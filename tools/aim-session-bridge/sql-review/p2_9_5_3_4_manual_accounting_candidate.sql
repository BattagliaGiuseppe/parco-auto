-- REVIEW ONLY. Load reversal helper before using edits/deletes. No legacy reconstruction.
create or replace function public.trg_sync_turn_hours_to_assets()
returns trigger language plpgsql security definer set search_path=pg_catalog,public
as $$
declare
 v_car uuid; v_team uuid; v_time timestamptz; v_h numeric; v_op uuid:=gen_random_uuid();
 v_actor uuid:=auth.uid(); v_mounts uuid[]; v_components uuid[];
 v_old_count boolean:=false; v_new_count boolean:=false;
 v_before record; v_after record; v_original uuid; v_original_count integer;
begin
 if tg_op in ('UPDATE','DELETE') then
  v_old_count:=coalesce(old.hours_source,'turn')<>'connected' and coalesce(old.minutes,0)>0;
 end if;
 if tg_op in ('INSERT','UPDATE') then
  if coalesce(new.minutes,0)<0 then raise exception 'Durata turno negativa';end if;
  v_new_count:=coalesce(new.hours_source,'turn')<>'connected' and coalesce(new.minutes,0)>0;
 end if;
 -- Official turns are projections of the connected session, not independent
 -- accounting records. Direct deletion or origin/link changes are unsafe.
 if tg_op='DELETE' then
  if coalesce(old.hours_source,'turn')='connected' or old.connected_session_id is not null then
   raise exception 'Manual ledger review: turno automatico protetto';
  end if;
 end if;
 if tg_op='INSERT' then
  if coalesce(new.hours_source,'turn')='connected' or new.connected_session_id is not null then
   if coalesce(new.hours_source,'turn')<>'connected' or new.connected_session_id is null
    or not exists(select 1 from public.connected_sessions s
     join public.event_cars ec on ec.id=new.event_car_id and ec.team_id=new.team_id and ec.car_id=s.car_id
     where s.id=new.connected_session_id and s.team_id=new.team_id and s.activity_type='track'
      and new.minutes=greatest(
       case when coalesce(s.track_seconds,s.engine_seconds,0)>0 then 1 else 0 end,
       round(coalesce(nullif(s.track_seconds,0),s.engine_seconds,0)/60.0)::integer)
      and new.recorded_at=coalesce(s.track_entry_at,s.started_at)
      and (s.event_car_turn_id is null or s.event_car_turn_id=new.id))
    or exists(select 1 from public.event_car_turns t where t.connected_session_id=new.connected_session_id and t.id<>new.id)
   then raise exception 'Manual ledger review: collegamento automatico non valido';end if;
   return new;
  end if;
 end if;
 if tg_op='UPDATE' then
  if new.team_id is distinct from old.team_id or new.id is distinct from old.id then
   raise exception 'Manual ledger review: identità turno immutabile';end if;
  if new.event_car_id is not distinct from old.event_car_id and new.minutes is not distinct from old.minutes
   and new.recorded_at is not distinct from old.recorded_at
   and new.hours_source is not distinct from old.hours_source
   and new.connected_session_id is not distinct from old.connected_session_id then
   if coalesce(old.hours_source,'turn')='connected' or old.connected_session_id is not null then
    if (to_jsonb(new)->'laps') is distinct from (to_jsonb(old)->'laps')
     or (to_jsonb(new)->'event_session_id') is distinct from (to_jsonb(old)->'event_session_id')
    then raise exception 'Manual ledger review: dati automatici protetti';end if;
   end if;
   return new;
  end if;
  if coalesce(old.hours_source,'turn')='connected' or coalesce(new.hours_source,'turn')='connected' or old.connected_session_id is not null or new.connected_session_id is not null then
   -- Only the internal transaction can create a matching receipt. No caller-supplied flags.
   if v_old_count and coalesce(new.hours_source,'turn')='connected'
    and new.connected_session_id is not null and old.connected_session_id is null
    and new.event_car_id=old.event_car_id and to_regclass('public.manual_aim_reconciliation_receipts') is not null then
    if exists(select 1 from public.manual_aim_reconciliation_receipts r
      join public.manual_aim_reconciliation_intents i on i.id=r.intent_id and i.team_id=r.team_id
      join public.manual_turn_hour_reversals v on v.reversal_operation_id=r.reversal_operation_id
       and v.team_id=r.team_id and v.turn_id=r.turn_id and v.original_operation_id=i.original_operation_id
      join public.connected_sessions s on s.id=r.session_id and s.team_id=r.team_id and s.car_id=i.car_id
      where r.team_id=old.team_id and r.turn_id=old.id and r.session_id=new.connected_session_id
       and r.original_turn=to_jsonb(old) and i.turn_id=old.id and v.actor_user_id=i.actor_user_id
       and new.minutes=greatest(1,round(coalesce(nullif(s.track_seconds,0),s.engine_seconds)/60.0)::integer))
    then return new;end if;
   end if;
   raise exception 'Manual ledger review: cambio origine o dati automatici richiede riconciliazione';
  end if;
 end if;
 if v_old_count then
  if v_actor is null then raise exception 'Manual ledger review: identità operatore mancante';end if;
  perform pg_advisory_xact_lock(hashtextextended('mm-aim-ingest:'||old.team_id::text,0));
  select count(distinct m.operation_id) into v_original_count
   from public.manual_turn_hour_movements m
   where m.team_id=old.team_id and m.turn_id=old.id
    and not exists(select 1 from public.manual_turn_hour_reversals r
     where r.original_operation_id=m.operation_id or r.reversal_operation_id=m.operation_id);
  if v_original_count<>1 then raise exception 'Manual ledger review: attribuzione originale non univoca';end if;
  select m.operation_id into v_original from public.manual_turn_hour_movements m
   where m.team_id=old.team_id and m.turn_id=old.id
    and not exists(select 1 from public.manual_turn_hour_reversals r
     where r.original_operation_id=m.operation_id or r.reversal_operation_id=m.operation_id) limit 1;
  perform public.reverse_manual_turn_operation(old.team_id,old.id,v_original,
   case when tg_op='DELETE' then 'Cancellazione turno manuale' else 'Modifica turno manuale' end);
 end if;
 if tg_op='DELETE' then return old;end if;
 if not v_new_count then return new;end if;
 if v_actor is null or new.connected_session_id is not null or new.recorded_at is null then
  raise exception 'Manual ledger review: identità o orario non verificato';
 end if;
 v_team:=new.team_id;v_time:=new.recorded_at;v_h:=new.minutes/60.0;
 select ec.car_id into v_car from public.event_cars ec where ec.id=new.event_car_id and ec.team_id=v_team;
 if v_car is null then raise exception 'Manual ledger review: vettura non valida';end if;
 -- Same lock as Bridge dedup. Reverse order guard for already imported sessions.
 perform pg_advisory_xact_lock(hashtextextended('mm-aim-ingest:'||v_team::text,0));
 select * into v_before from public.cars where id=v_car and team_id=v_team for update;
 if not found then raise exception 'Manual ledger review: vettura non valida';end if;
 if exists(select 1 from public.connected_sessions s join public.event_cars ec on ec.id=new.event_car_id and ec.team_id=v_team
  join public.events e on e.id=ec.event_id and e.team_id=v_team
  where s.team_id=v_team and s.car_id=v_car and
   ((s.started_at at time zone 'Europe/Rome')::date between e.date and coalesce(e.end_date,e.date)
   or (s.started_at at time zone 'Europe/Rome')::date=(v_time at time zone 'Europe/Rome')::date)) then
  raise exception 'Manual ledger review: sessione automatica compatibile già presente';
 end if;
 select coalesce(array_agg(cc.id order by cc.id),array[]::uuid[]),coalesce(array_agg(distinct cc.component_id order by cc.component_id),array[]::uuid[])
 into v_mounts,v_components from public.car_components cc where cc.team_id=v_team and cc.car_id=v_car
  and coalesce(cc.mounted_at,cc.installed_at)<=v_time and (cc.removed_at is null or cc.removed_at>v_time);
 if cardinality(v_mounts)<>cardinality(v_components) or exists(select 1 from unnest(v_components) x(id) left join public.components c on c.id=x.id and c.team_id=v_team where c.id is null)
 or exists(select 1 from public.components c where c.team_id=v_team and c.car_id=v_car and coalesce(c.is_active,true)
 and not exists(select 1 from public.car_components cc where cc.team_id=v_team and cc.component_id=c.id))
 then raise exception 'Manual ledger review: storico componenti incompleto';end if;
 update public.cars set hours=coalesce(hours,0)+v_h,total_hours=coalesce(total_hours,0)+v_h where id=v_car and team_id=v_team returning * into v_after;
 insert into public.manual_turn_hour_movements(team_id,turn_id,car_id,actor_user_id,operation_id,target_kind,target_id,counter_name,before_value,after_value)
 values(v_team,new.id,v_car,v_actor,v_op,'car',v_car,'hours',v_before.hours,v_after.hours),
 (v_team,new.id,v_car,v_actor,v_op,'car',v_car,'total_hours',v_before.total_hours,v_after.total_hours);
 for v_before in select * from public.car_components where id=any(v_mounts) and team_id=v_team and car_id=v_car order by id for update loop
  update public.car_components set hours_used=coalesce(hours_used,0)+v_h where id=v_before.id and team_id=v_team returning * into v_after;
  insert into public.manual_turn_hour_movements(team_id,turn_id,car_id,actor_user_id,operation_id,target_kind,target_id,counter_name,before_value,after_value)
  values(v_team,new.id,v_car,v_actor,v_op,'mount',v_before.id,'hours_used',v_before.hours_used,v_after.hours_used);
 end loop;
 for v_before in select * from public.components where id=any(v_components) and team_id=v_team order by id for update loop
  if v_before.last_maintenance_date>=(v_time at time zone 'Europe/Rome')::date then raise exception 'Manual ledger review: revisione successiva';end if;
  update public.components set hours=coalesce(hours,0)+v_h,life_hours=coalesce(life_hours,0)+v_h,work_hours=coalesce(work_hours,0)+v_h
   where id=v_before.id and team_id=v_team returning * into v_after;
  insert into public.manual_turn_hour_movements(team_id,turn_id,car_id,actor_user_id,operation_id,target_kind,target_id,counter_name,before_value,after_value)
  values(v_team,new.id,v_car,v_actor,v_op,'component',v_before.id,'hours',v_before.hours,v_after.hours),
  (v_team,new.id,v_car,v_actor,v_op,'component',v_before.id,'life_hours',v_before.life_hours,v_after.life_hours),
  (v_team,new.id,v_car,v_actor,v_op,'component',v_before.id,'work_hours',v_before.work_hours,v_after.work_hours);
 end loop;
 return new;
end;
$$;
revoke all on function public.trg_sync_turn_hours_to_assets() from public,anon,authenticated;

-- Separate SECURITY INVOKER guard: direct browser mutations cannot create or
-- relink official turn projections, even if an existing session happens to
-- match the submitted duration. Trusted definer reconciliation still works.
create function public.guard_connected_turn_client_write()
returns trigger language plpgsql security invoker set search_path=pg_catalog,public
as $guard$
begin
 if current_user in ('anon','authenticated') then
  if tg_op='INSERT' then
   if coalesce(new.hours_source,'turn')='connected' or new.connected_session_id is not null then
    raise exception 'Manual ledger review: creazione turno automatico riservata al server' using errcode='42501';
   end if;
  elsif tg_op='UPDATE' then
   if (old.connected_session_id is distinct from new.connected_session_id
       or old.hours_source is distinct from new.hours_source)
    and (old.connected_session_id is not null or new.connected_session_id is not null
      or coalesce(old.hours_source,'turn')='connected' or coalesce(new.hours_source,'turn')='connected') then
    raise exception 'Manual ledger review: collegamento automatico riservato al server' using errcode='42501';
   end if;
  elsif tg_op='DELETE' then
   if old.connected_session_id is not null or coalesce(old.hours_source,'turn')='connected' then
    raise exception 'Manual ledger review: cancellazione turno automatico non consentita' using errcode='42501';
   end if;
  end if;
 end if;
 if tg_op='DELETE' then return old;end if;
 return new;
end;
$guard$;
revoke all on function public.guard_connected_turn_client_write() from public,anon,authenticated,service_role;
create trigger trg_guard_connected_turn_client_write before insert or update or delete
 on public.event_car_turns for each row execute function public.guard_connected_turn_client_write();
