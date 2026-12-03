-- REVIEW ONLY. Not a migration. Apply only on disposable CI.
-- Preserve the existing RPC and non-Bridge behavior; strict historical attribution
-- for official external Bridge sessions. No fallback to current car assignment.
create or replace function public.apply_connected_session_hours(p_session_id uuid)
returns numeric language plpgsql security definer set search_path to 'public'
as $function$
declare
  s public.connected_sessions%rowtype;
  d public.connected_devices%rowtype;
  h numeric;
  v_estimated boolean:=false;
  v_hours_basis text:='engine_signal';
  v_strict boolean;
  v_mounts uuid[];
  v_components uuid[];
  v_session_day date;
begin
  select * into s from public.connected_sessions where id=p_session_id for update;
  if not found then raise exception 'Sessione connessa non trovata'; end if;
  select * into d from public.connected_devices where id=s.device_id and team_id=s.team_id;
  if found and d.acquisition_mode='smartphone' then
    v_estimated:=true;
    v_hours_basis:='gps_activity_estimate';
  end if;
  h:=greatest(0,coalesce(s.engine_seconds,0))/3600.0;
  if h=0 then return 0; end if;
  if exists(select 1 from public.connected_hour_ledger where connected_session_id=p_session_id and reversed_at is null) then return 0; end if;

  -- Serialize attribution with other applications to this vehicle.
  perform 1 from public.cars where id=s.car_id and team_id=s.team_id for update;
  if not found then raise exception 'Vettura non valida per team'; end if;
  v_strict:=coalesce(s.metadata->>'bridge_ingest','false')='true' and s.source='external_logger';
  if v_strict then
    if s.started_at is null or s.ended_at is null or s.ended_at<=s.started_at then
      raise exception 'Historical hours review: finestra sessione non valida';
    end if;
    v_session_day:=(s.started_at at time zone 'Europe/Rome')::date;

    -- Never charge the whole session to a part installed/removed mid-session.
    if exists(select 1 from public.car_components cc where cc.team_id=s.team_id and cc.car_id=s.car_id
      and coalesce(cc.mounted_at,cc.installed_at,cc.created_at,'-infinity'::timestamptz)<s.ended_at
      and (cc.removed_at is null or cc.removed_at>s.started_at)
      and (coalesce(cc.mounted_at,cc.installed_at) is null
        or coalesce(cc.mounted_at,cc.installed_at)>s.started_at
        or cc.removed_at<s.ended_at)) then
      raise exception 'Historical hours review: montaggio incerto o cambio durante sessione';
    end if;
    if exists(select 1 from public.components c where c.team_id=s.team_id and c.car_id=s.car_id
      and coalesce(c.is_active,true)
      and not exists(select 1 from public.car_components cc where cc.team_id=s.team_id and cc.component_id=c.id)) then
      raise exception 'Historical hours review: componente attivo senza storico montaggi';
    end if;
    select coalesce(array_agg(cc.id order by cc.id),array[]::uuid[]),
           coalesce(array_agg(distinct cc.component_id order by cc.component_id),array[]::uuid[])
      into v_mounts,v_components
      from public.car_components cc
     where cc.team_id=s.team_id and cc.car_id=s.car_id
       and coalesce(cc.mounted_at,cc.installed_at)<=s.started_at
       and (cc.removed_at is null or cc.removed_at>=s.ended_at);
    if cardinality(v_mounts)<>cardinality(v_components) then
      raise exception 'Historical hours review: montaggi sovrapposti';
    end if;
    if exists(select 1 from unnest(v_components) as x(id)
      left join public.components c on c.id=x.id and c.team_id=s.team_id where c.id is null) then
      raise exception 'Historical hours review: componente non valido per team';
    end if;
    if exists(select 1 from public.car_components cc where cc.team_id=s.team_id and cc.component_id=any(v_components)
      and cc.car_id<>s.car_id and coalesce(cc.mounted_at,cc.installed_at,cc.created_at,'-infinity'::timestamptz)<s.ended_at
      and (cc.removed_at is null or cc.removed_at>s.started_at)) then
      raise exception 'Historical hours review: componente su altra vettura';
    end if;
    -- The meaning of post-revision work counters must be resolved manually
    -- if a service/reset happened on or after the recorded session date.
    if exists(select 1 from public.components c where c.team_id=s.team_id and c.id=any(v_components)
      and c.last_maintenance_date>=v_session_day) then
      raise exception 'Historical hours review: revisione successiva o in giornata';
    end if;
  else
    select coalesce(array_agg(cc.id order by cc.id),array[]::uuid[]) into v_mounts
      from public.car_components cc where cc.team_id=s.team_id and cc.car_id=s.car_id
       and coalesce(cc.mounted_at,cc.installed_at,cc.created_at,'-infinity'::timestamptz)<=s.started_at
       and (cc.removed_at is null or cc.removed_at>s.started_at);
    select coalesce(array_agg(q.id order by q.id),array[]::uuid[]) into v_components
      from (select cc.component_id as id from public.car_components cc where cc.id=any(v_mounts) and cc.team_id=s.team_id
        union select c.id from public.components c where c.team_id=s.team_id and c.car_id=s.car_id and coalesce(c.is_active,true)) q;
  end if;
  if v_estimated then
    update public.connected_sessions set metadata=coalesce(metadata,'{}'::jsonb)||jsonb_build_object(
      'engine_time_estimated',true,'hours_basis',v_hours_basis,'acquisition_mode','smartphone') where id=s.id;
  end if;
  update public.cars c set hours=greatest(0,coalesce(c.hours,0)+h),total_hours=greatest(0,coalesce(c.total_hours,0)+h)
   where c.id=s.car_id and c.team_id=s.team_id;
  update public.car_components cc set hours_used=greatest(0,coalesce(cc.hours_used,0)+h)
   where cc.id=any(v_mounts) and cc.team_id=s.team_id and cc.car_id=s.car_id;
  update public.components c set hours=greatest(0,coalesce(c.hours,0)+h),life_hours=greatest(0,coalesce(c.life_hours,0)+h),work_hours=greatest(0,coalesce(c.work_hours,0)+h)
   where c.id=any(v_components) and c.team_id=s.team_id;
  insert into public.connected_hour_ledger(team_id,connected_session_id,car_id,hours_delta,metadata)
  values(s.team_id,s.id,s.car_id,h,jsonb_build_object(
    'source','device_ingest','engine_seconds',s.engine_seconds,'hours_basis',v_hours_basis,
    'engine_time_estimated',v_estimated,'acquisition_mode',coalesce(d.acquisition_mode,'unknown'),
    'attribution_version','p2.9.5.3.4-D','historical_strict',v_strict,
    'mount_ids',to_jsonb(v_mounts),'component_ids',to_jsonb(v_components)));
  return h;
end;
$function$;
revoke all on function public.apply_connected_session_hours(uuid) from public,anon,authenticated;
