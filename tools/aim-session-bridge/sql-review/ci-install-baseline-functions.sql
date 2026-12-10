-- Selected baseline function definitions retrieved read-only. CI only; not a migration.
CREATE OR REPLACE FUNCTION public.apply_connected_routing_mapping(p_team_id uuid, p_observation_id uuid, p_car_id uuid, p_device_id uuid DEFAULT NULL::uuid, p_replace_conflicts boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.connected_routing_observations%rowtype;
  d public.connected_devices%rowtype;
  a public.connected_vehicle_aliases%rowtype;
  m public.connected_device_car_assignments%rowtype;
  v_device_id uuid;
  v_provider text;
  v_vehicle text;
  v_vehicle_norm text;
  v_serial text;
  v_external text;
  v_next timestamptz;
  v_old_end timestamptz;
  v_basis text[];
begin
  if not public.has_team_permission(p_team_id,'devices.edit') then raise exception 'Permesso devices.edit richiesto'; end if;
  select * into o from public.connected_routing_observations where id=p_observation_id and team_id=p_team_id for update;
  if not found then raise exception 'Osservazione routing non valida'; end if;
  if not exists(select 1 from public.cars where id=p_car_id and team_id=p_team_id) then raise exception 'Vettura non valida per il team'; end if;

  v_device_id := coalesce(p_device_id,o.resolved_device_id);
  if v_device_id is null then raise exception 'Seleziona il logger da associare prima di salvare il mapping'; end if;
  select * into d from public.connected_devices where id=v_device_id and team_id=p_team_id and status='active' for update;
  if not found then raise exception 'Logger non valido o non attivo'; end if;

  insert into public.connected_bridge_devices(team_id,bridge_id,device_id,enabled)
  values(p_team_id,o.bridge_id,d.id,true)
  on conflict (bridge_id,device_id) do update set enabled=true;

  v_provider := coalesce(public.normalize_connected_routing_text(o.provider),'aim_race_studio');
  v_vehicle := nullif(btrim(coalesce(o.identity->>'vehicle_profile',o.identity->>'vehicle','')),'');
  v_vehicle_norm := public.normalize_connected_routing_text(v_vehicle);
  v_serial := nullif(btrim(o.identity->>'serial_number'),'');
  v_external := nullif(btrim(o.identity->>'external_device_id'),'');

  -- Hardware identity -> selected logical logger.
  if v_serial is not null then
    if exists(select 1 from public.connected_devices x where x.team_id=p_team_id and x.id<>d.id and x.status='active' and public.normalize_connected_routing_text(x.serial_number)=public.normalize_connected_routing_text(v_serial)) then
      if not p_replace_conflicts then raise exception 'Questo seriale è già associato a un altro logger del team'; end if;
      update public.connected_devices set serial_number=null where team_id=p_team_id and id<>d.id and public.normalize_connected_routing_text(serial_number)=public.normalize_connected_routing_text(v_serial);
    end if;
    if d.serial_number is not null and public.normalize_connected_routing_text(d.serial_number) is distinct from public.normalize_connected_routing_text(v_serial) and not p_replace_conflicts then
      raise exception 'Il logger selezionato ha già un seriale differente';
    end if;
    update public.connected_devices set serial_number=v_serial where id=d.id;
  end if;

  if v_external is not null then
    if exists(select 1 from public.connected_devices x where x.team_id=p_team_id and x.id<>d.id and x.status='active' and public.normalize_connected_routing_text(x.external_device_id)=public.normalize_connected_routing_text(v_external)) then
      if not p_replace_conflicts then raise exception 'Questo external_device_id è già associato a un altro logger del team'; end if;
      update public.connected_devices set external_device_id=null where team_id=p_team_id and id<>d.id and public.normalize_connected_routing_text(external_device_id)=public.normalize_connected_routing_text(v_external);
    end if;
    if d.external_device_id is not null and public.normalize_connected_routing_text(d.external_device_id) is distinct from public.normalize_connected_routing_text(v_external) and not p_replace_conflicts then
      raise exception 'Il logger selezionato ha già un external_device_id differente';
    end if;
    update public.connected_devices set external_device_id=v_external where id=d.id;
  end if;

  -- Race Studio Vehicle -> car, date-aware.
  if v_vehicle_norm is not null then
    select * into a from public.connected_vehicle_aliases x
    where x.team_id=p_team_id and public.normalize_connected_routing_text(x.provider)=v_provider
      and x.alias_type='vehicle_profile' and x.alias_normalized=v_vehicle_norm
      and x.valid_from<=o.session_started_at and (x.valid_to is null or o.session_started_at<x.valid_to)
    order by x.valid_from desc limit 1 for update;

    if found and a.car_id is distinct from p_car_id then
      if not p_replace_conflicts then raise exception 'Il Vehicle % è già associato a un''altra vettura in questa data',v_vehicle; end if;
      v_old_end:=a.valid_to;
      if a.valid_from=o.session_started_at then
        update public.connected_vehicle_aliases set car_id=p_car_id,source='resolver',metadata=metadata||jsonb_build_object('manual_observation_id',o.id) where id=a.id;
      else
        update public.connected_vehicle_aliases set valid_to=o.session_started_at where id=a.id;
        insert into public.connected_vehicle_aliases(team_id,provider,alias_type,alias_value,alias_normalized,car_id,valid_from,valid_to,source,metadata)
        values(p_team_id,v_provider,'vehicle_profile',v_vehicle,v_vehicle_norm,p_car_id,o.session_started_at,v_old_end,'resolver',jsonb_build_object('manual_observation_id',o.id));
      end if;
    elsif not found then
      select min(x.valid_from) into v_next from public.connected_vehicle_aliases x
      where x.team_id=p_team_id and public.normalize_connected_routing_text(x.provider)=v_provider
        and x.alias_type='vehicle_profile' and x.alias_normalized=v_vehicle_norm and x.valid_from>o.session_started_at;
      insert into public.connected_vehicle_aliases(team_id,provider,alias_type,alias_value,alias_normalized,car_id,valid_from,valid_to,source,metadata)
      values(p_team_id,v_provider,'vehicle_profile',v_vehicle,v_vehicle_norm,p_car_id,o.session_started_at,v_next,'resolver',jsonb_build_object('manual_observation_id',o.id));
    end if;
  end if;

  -- Logger -> car. A move converts fixed routing into historical routing.
  if d.routing_mode='fixed_car' and d.car_id is distinct from p_car_id then
    if not p_replace_conflicts then raise exception 'Il logger è fissato a un''altra vettura. Conferma lo spostamento per attivare lo storico assegnazioni.'; end if;
    update public.connected_devices set routing_mode='assignment_history' where id=d.id;
    if d.created_at<o.session_started_at then
      insert into public.connected_device_car_assignments(team_id,device_id,car_id,valid_from,valid_to,source,metadata)
      values(p_team_id,d.id,d.car_id,d.created_at,o.session_started_at,'migration',jsonb_build_object('converted_from_fixed_car',true,'manual_observation_id',o.id));
    end if;
    insert into public.connected_device_car_assignments(team_id,device_id,car_id,valid_from,valid_to,source,metadata)
    values(p_team_id,d.id,p_car_id,o.session_started_at,null,'resolver',jsonb_build_object('manual_observation_id',o.id));
    update public.connected_devices set car_id=p_car_id where id=d.id;

  elsif d.routing_mode='assignment_history' then
    select * into m from public.connected_device_car_assignments x
    where x.team_id=p_team_id and x.device_id=d.id and x.valid_from<=o.session_started_at
      and (x.valid_to is null or o.session_started_at<x.valid_to)
    order by x.valid_from desc limit 1 for update;

    if found and m.car_id is distinct from p_car_id then
      if not p_replace_conflicts then raise exception 'Il logger risulta assegnato a un''altra vettura in questa data'; end if;
      v_old_end:=m.valid_to;
      if m.valid_from=o.session_started_at then
        update public.connected_device_car_assignments set car_id=p_car_id,source='resolver',metadata=metadata||jsonb_build_object('manual_observation_id',o.id) where id=m.id;
      else
        update public.connected_device_car_assignments set valid_to=o.session_started_at where id=m.id;
        insert into public.connected_device_car_assignments(team_id,device_id,car_id,valid_from,valid_to,source,metadata)
        values(p_team_id,d.id,p_car_id,o.session_started_at,v_old_end,'resolver',jsonb_build_object('manual_observation_id',o.id));
      end if;
    elsif not found then
      select min(x.valid_from) into v_next from public.connected_device_car_assignments x where x.team_id=p_team_id and x.device_id=d.id and x.valid_from>o.session_started_at;
      insert into public.connected_device_car_assignments(team_id,device_id,car_id,valid_from,valid_to,source,metadata)
      values(p_team_id,d.id,p_car_id,o.session_started_at,v_next,'resolver',jsonb_build_object('manual_observation_id',o.id));
    end if;
    if exists(select 1 from public.connected_device_car_assignments x where x.device_id=d.id and x.car_id=p_car_id and x.valid_from<=now() and (x.valid_to is null or now()<x.valid_to)) then
      update public.connected_devices set car_id=p_car_id where id=d.id;
    end if;
  end if;

  v_basis:=coalesce(o.resolution_basis,'{}'::text[]);
  if not ('manual_mapping'=any(v_basis)) then v_basis:=array_append(v_basis,'manual_mapping'); end if;
  update public.connected_routing_observations set
    status='needs_mapping',resolved_device_id=d.id,resolved_car_id=p_car_id,
    reason_code='mapping_configured_retry_required',
    message='Mapping salvato. In attesa della nuova verifica automatica del bridge.',
    resolution_basis=v_basis,resolved_at=null
  where id=o.id;

  return jsonb_build_object(
    'ok',true,'observation_id',o.id,'bridge_id',o.bridge_id,'device_id',d.id,'car_id',p_car_id,
    'vehicle_profile',v_vehicle,'status','mapping_configured_retry_required','safe_to_ingest',false,
    'message','Mapping configurato. Il bridge deve rieseguire il resolver prima dell''Official Ingest.'
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.apply_connected_session_hours(p_session_id uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s public.connected_sessions%rowtype;
  d public.connected_devices%rowtype;
  h numeric;
  v_estimated boolean := false;
  v_hours_basis text := 'engine_signal';
begin
  select * into s from public.connected_sessions where id=p_session_id for update;
  if not found then raise exception 'Sessione connessa non trovata'; end if;

  select * into d from public.connected_devices where id=s.device_id and team_id=s.team_id;
  if found and d.acquisition_mode='smartphone' then
    v_estimated := true;
    v_hours_basis := 'gps_activity_estimate';
  end if;

  h:=greatest(0,coalesce(s.engine_seconds,0))/3600.0;
  if h=0 then return 0; end if;

  if exists(select 1 from public.connected_hour_ledger where connected_session_id=p_session_id and reversed_at is null) then return 0; end if;

  if v_estimated then
    update public.connected_sessions
       set metadata=coalesce(metadata,'{}'::jsonb) || jsonb_build_object(
         'engine_time_estimated',true,
         'hours_basis',v_hours_basis,
         'acquisition_mode','smartphone'
       )
     where id=s.id;
  end if;

  update public.cars c
     set hours=greatest(0,coalesce(c.hours,0)+h),
         total_hours=greatest(0,coalesce(c.total_hours,0)+h)
   where c.id=s.car_id and c.team_id=s.team_id;

  with tm as(
    select distinct cc.id,cc.component_id
      from public.car_components cc
     where cc.team_id=s.team_id
       and cc.car_id=s.car_id
       and coalesce(cc.mounted_at,cc.installed_at,cc.created_at,'-infinity'::timestamptz)<=s.started_at
       and (cc.removed_at is null or cc.removed_at>s.started_at)
  ),
  um as(
    update public.car_components cc
       set hours_used=greatest(0,coalesce(cc.hours_used,0)+h)
      from tm
     where cc.id=tm.id
    returning tm.component_id
  ),
  tc as(
    select distinct component_id from um
    union
    select c.id from public.components c
     where c.team_id=s.team_id and c.car_id=s.car_id and coalesce(c.is_active,true)=true
  )
  update public.components c
     set hours=greatest(0,coalesce(c.hours,0)+h),
         life_hours=greatest(0,coalesce(c.life_hours,0)+h),
         work_hours=greatest(0,coalesce(c.work_hours,0)+h)
   where c.id in(select component_id from tc);

  insert into public.connected_hour_ledger(team_id,connected_session_id,car_id,hours_delta,metadata)
  values(
    s.team_id,
    s.id,
    s.car_id,
    h,
    jsonb_build_object(
      'source','device_ingest',
      'engine_seconds',s.engine_seconds,
      'hours_basis',v_hours_basis,
      'engine_time_estimated',v_estimated,
      'acquisition_mode',coalesce(d.acquisition_mode,'unknown')
    )
  );
  return h;
end;
$function$;

CREATE OR REPLACE FUNCTION public.apply_turn_hours_delta(p_event_car_id uuid, p_recorded_at timestamp with time zone, p_minutes_delta numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_car_id uuid;
  v_turn_time timestamptz := coalesce(p_recorded_at, now());
  v_minutes_delta numeric := coalesce(p_minutes_delta, 0);
  v_hours_delta numeric := coalesce(p_minutes_delta, 0) / 60.0;
begin
  if p_event_car_id is null or v_minutes_delta = 0 then
    return;
  end if;

  select ec.car_id
    into v_car_id
  from public.event_cars ec
  where ec.id = p_event_car_id;

  if v_car_id is null then
    raise exception 'Nessuna auto collegata a event_car_id=%', p_event_car_id;
  end if;

  update public.cars c
  set
    hours = greatest(0, coalesce(c.hours, 0) + v_hours_delta),
    total_hours = greatest(0, coalesce(c.total_hours, 0) + v_hours_delta)
  where c.id = v_car_id;

  with target_mounts as (
    select distinct
      cc.id as car_component_id,
      cc.component_id
    from public.car_components cc
    where cc.car_id = v_car_id
      and coalesce(cc.mounted_at, cc.installed_at, cc.created_at, '-infinity'::timestamptz) <= v_turn_time
      and (cc.removed_at is null or cc.removed_at > v_turn_time)
  ),
  updated_mounts as (
    update public.car_components cc
    set hours_used = greatest(0, coalesce(cc.hours_used, 0) + v_hours_delta)
    from target_mounts tm
    where cc.id = tm.car_component_id
    returning tm.component_id
  ),
  target_components as (
    select distinct component_id
    from updated_mounts

    union

    -- Fallback per vecchi dati dove il componente risulta collegato solo da components.car_id.
    select c.id as component_id
    from public.components c
    where c.car_id = v_car_id
      and coalesce(c.is_active, true) = true
  )
  update public.components c
  set
    hours = greatest(0, coalesce(c.hours, 0) + v_hours_delta),
    life_hours = greatest(0, coalesce(c.life_hours, 0) + v_hours_delta),
    work_hours = greatest(0, coalesce(c.work_hours, 0) + v_hours_delta)
  where c.id in (select component_id from target_components);
end;
$function$;

CREATE OR REPLACE FUNCTION public.trg_sync_turn_hours_to_assets()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ declare v_old jsonb; v_new jsonb; v_old_event_car_id uuid; v_new_event_car_id uuid; v_old_minutes numeric:=0; v_new_minutes numeric:=0; v_old_recorded_at timestamptz; v_new_recorded_at timestamptz; v_old_counts boolean:=true; v_new_counts boolean:=true; begin if tg_op in ('UPDATE','DELETE') then v_old:=to_jsonb(old); v_old_event_car_id:=nullif(v_old->>'event_car_id','')::uuid; v_old_minutes:=coalesce(nullif(v_old->>'minutes','')::numeric,0); v_old_recorded_at:=coalesce(nullif(v_old->>'recorded_at','')::timestamptz,nullif(v_old->>'created_at','')::timestamptz,now()); v_old_counts:=coalesce(nullif(v_old->>'hours_source',''),'turn')<>'connected'; end if; if tg_op in ('INSERT','UPDATE') then v_new:=to_jsonb(new); v_new_event_car_id:=nullif(v_new->>'event_car_id','')::uuid; v_new_minutes:=coalesce(nullif(v_new->>'minutes','')::numeric,0); v_new_recorded_at:=coalesce(nullif(v_new->>'recorded_at','')::timestamptz,nullif(v_new->>'created_at','')::timestamptz,now()); v_new_counts:=coalesce(nullif(v_new->>'hours_source',''),'turn')<>'connected'; if v_new_minutes<0 then raise exception 'event_car_turns.minutes non può essere negativo: %',v_new_minutes; end if; end if; if tg_op='INSERT' then if v_new_counts then perform public.apply_turn_hours_delta(v_new_event_car_id,v_new_recorded_at,v_new_minutes); end if; return new; elsif tg_op='DELETE' then if v_old_counts then perform public.apply_turn_hours_delta(v_old_event_car_id,v_old_recorded_at,-v_old_minutes); end if; return old; end if; if not v_old_counts and not v_new_counts then return new; end if; if v_old_counts and not v_new_counts then perform public.apply_turn_hours_delta(v_old_event_car_id,v_old_recorded_at,-v_old_minutes); return new; end if; if not v_old_counts and v_new_counts then perform public.apply_turn_hours_delta(v_new_event_car_id,v_new_recorded_at,v_new_minutes); return new; end if; if v_old_event_car_id is not distinct from v_new_event_car_id and v_old_recorded_at is not distinct from v_new_recorded_at then perform public.apply_turn_hours_delta(v_new_event_car_id,v_new_recorded_at,v_new_minutes-v_old_minutes); else perform public.apply_turn_hours_delta(v_old_event_car_id,v_old_recorded_at,-v_old_minutes); perform public.apply_turn_hours_delta(v_new_event_car_id,v_new_recorded_at,v_new_minutes); end if; return new; end; $function$;
revoke all on function public.apply_turn_hours_delta(uuid,timestamptz,numeric), public.apply_connected_session_hours(uuid), public.trg_sync_turn_hours_to_assets(), public.reconcile_connected_session(uuid,boolean) from public,anon,authenticated;
revoke all on function public.apply_connected_routing_mapping(uuid,uuid,uuid,uuid,boolean) from public,anon;
grant execute on function public.apply_connected_routing_mapping(uuid,uuid,uuid,uuid,boolean) to authenticated;
create trigger trg_sync_turn_hours_to_assets after insert or update or delete on public.event_car_turns for each row execute function public.trg_sync_turn_hours_to_assets();
create unique index event_car_turns_connected_session_uidx on public.event_car_turns(connected_session_id) where connected_session_id is not null;
create unique index connected_hour_ledger_connected_session_id_key on public.connected_hour_ledger(connected_session_id);
