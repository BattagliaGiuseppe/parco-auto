\set ON_ERROR_STOP on
-- Isolated parity extension, after synthetic regression suites. Selected
-- production function definitions captured read-only on 2026-12-07; no data.
alter table public.connected_devices add column default_driver_id uuid, add column hybrid_fallback_activated_at timestamptz;
alter table public.circuits add column name text,add column created_at timestamptz default now();
alter table public.events alter column id set default gen_random_uuid(),add column name text,
 add column notes text,add column created_at timestamptz default now(),
 add column connected_day_key text,add column hours_total_event numeric default 0;
create unique index ci_event_day_key on public.events(team_id,connected_day_key) where connected_day_key is not null;
alter table public.event_cars alter column id set default gen_random_uuid(),add column status text,add column notes text;
create unique index ci_event_car_pair on public.event_cars(event_id,car_id);
alter table public.event_car_turns alter column id set default gen_random_uuid(),
 add column fuel_end_liters numeric,add column created_by_team_user_id uuid;
alter table public.event_car_turn_metrics add column technical_notes text;
-- Replace the permissive test stub with the baseline production permission function.


CREATE OR REPLACE FUNCTION public.has_team_permission(p_team uuid, p_permission text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_team_user_id uuid;
  v_role text;
  v_override boolean;
begin
  if p_team is null or nullif(trim(coalesce(p_permission,'')),'') is null or auth.uid() is null then
    return false;
  end if;

  if not exists (select 1 from public.app_permissions ap where ap.code=p_permission) then
    return false;
  end if;

  select tu.id, tu.role
    into v_team_user_id, v_role
  from public.team_users tu
  where tu.team_id=p_team
    and tu.auth_user_id=auth.uid()
    and coalesce(tu.is_active,true)=true
  order by tu.created_at asc
  limit 1;

  if v_team_user_id is null then
    return false;
  end if;

  if v_role='owner' then
    return true;
  end if;

  select tup.is_allowed
    into v_override
  from public.team_user_permissions tup
  where tup.team_user_id=v_team_user_id
    and tup.permission_code=p_permission;

  if found then
    return coalesce(v_override,false);
  end if;

  return exists (
    select 1
    from public.role_permissions rp
    where rp.role=v_role
      and rp.permission_code=p_permission
  );
end;
$function$;
CREATE OR REPLACE FUNCTION public.apply_connected_default_driver_to_turn()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_driver_id uuid;
begin
  if new.connected_session_id is not null and new.driver_id is null then
    select d.default_driver_id into v_driver_id
    from public.connected_sessions s
    join public.connected_devices d on d.id=s.device_id and d.team_id=s.team_id
    where s.id=new.connected_session_id and s.team_id=new.team_id;

    if v_driver_id is not null then
      new.driver_id:=v_driver_id;
    end if;
  end if;
  return new;
end;
$function$;
CREATE OR REPLACE FUNCTION public.guard_hybrid_session_overlap()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare d public.connected_devices%rowtype;
begin
  select * into d from public.connected_devices where id=new.device_id;
  if d.acquisition_mode<>'hybrid' then return new; end if;

  if new.source='stream_segmenter' and d.session_authority='smartphone' and d.hybrid_fallback_activated_at is not null then
    new.source:='smartphone_fallback';
    new.metadata:=coalesce(new.metadata,'{}'::jsonb) || jsonb_build_object(
      'hybrid_fallback',true,
      'fallback_activated_at',d.hybrid_fallback_activated_at,
      'primary_authority','external_logger'
    );
  end if;

  if new.source in ('external_logger','smartphone_fallback') and exists(
    select 1 from public.connected_sessions s
     where s.device_id=new.device_id
       and s.id is distinct from new.id
       and s.source in ('external_logger','smartphone_fallback')
       and s.source<>new.source
       and s.started_at < coalesce(new.ended_at,new.started_at+interval '48 hours')
       and coalesce(s.ended_at,s.started_at+interval '48 hours') > new.started_at
  ) then
    raise exception 'Conflitto sessione ibrida: dati logger e fallback smartphone sovrapposti. Nessuna ora duplicata applicata.';
  end if;

  return new;
end;
$function$;
CREATE OR REPLACE FUNCTION public.reconcile_connected_session(p_session uuid, p_force boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s public.connected_sessions%rowtype; v_event public.events%rowtype; v_event_car public.event_cars%rowtype; v_event_session public.event_sessions%rowtype; v_turn public.event_car_turns%rowtype; v_circuit_id uuid; v_circuit_name text; v_event_date date; v_event_name text; v_day_key text; v_avg_lap numeric; v_minutes integer; v_created_event boolean := false; v_note text; v_geo jsonb; v_default_driver_id uuid;
begin
  select * into s from public.connected_sessions where id=p_session for update;
  if not found then raise exception 'Sessione connessa non trovata'; end if;
  if s.activity_type <> 'track' then
    update public.connected_sessions set reconciliation_status='not_applicable', reconciled_at=now(), reconciliation_message=case when s.activity_type='engine_only' then 'Attività motore senza ingresso pista: ore registrate, nessun turno creato' else 'Attività pista non rilevata' end where id=s.id;
    return jsonb_build_object('reconciled',false,'not_applicable',true,'activity_type',s.activity_type);
  end if;
  if s.event_car_turn_id is not null and exists(select 1 from public.event_car_turns t where t.id=s.event_car_turn_id and t.connected_session_id=s.id) then
    update public.connected_sessions set reconciliation_status='reconciled',reconciled_at=coalesce(reconciled_at,now()),reconciliation_message='Già riconciliata' where id=s.id;
    return jsonb_build_object('reconciled',true,'duplicate',true,'event_id',s.event_id,'event_car_id',s.event_car_id,'event_session_id',s.event_session_id,'turn_id',s.event_car_turn_id,'day_group_key',s.day_group_key);
  end if;
  v_circuit_id := s.detected_circuit_id;
  if v_circuit_id is null and s.gps_latitude is not null and s.gps_longitude is not null then
    v_geo := public.detect_connected_circuit(s.team_id,s.gps_latitude,s.gps_longitude);
    if coalesce((v_geo->>'matched')::boolean,false) then
      v_circuit_id := (v_geo->>'circuit_id')::uuid; v_circuit_name := v_geo->>'circuit_name';
      update public.connected_sessions set detected_circuit_id=v_circuit_id,detection_confidence=greatest(coalesce(detection_confidence,0),coalesce((v_geo->>'confidence')::numeric,0.7)),track_name=coalesce(nullif(track_name,''),v_circuit_name) where id=s.id;
    end if;
  end if;
  if v_circuit_id is null and nullif(trim(coalesce(s.track_name,'')),'') is not null then
    select c.id,c.name into v_circuit_id,v_circuit_name from public.circuits c where c.team_id=s.team_id and lower(trim(c.name))=lower(trim(s.track_name)) order by c.created_at limit 1;
    if v_circuit_id is not null then update public.connected_sessions set detected_circuit_id=v_circuit_id,detection_confidence=greatest(coalesce(detection_confidence,0),0.80) where id=s.id; end if;
  elsif v_circuit_id is not null then select name into v_circuit_name from public.circuits where id=v_circuit_id and team_id=s.team_id; end if;
  v_event_date := (s.started_at at time zone 'Europe/Rome')::date;
  v_day_key := to_char(v_event_date,'YYYY-MM-DD') || ':' || coalesce(v_circuit_id::text, md5(lower(trim(coalesce(s.track_name,'unknown')))));
  update public.connected_sessions set day_group_key=v_day_key where id=s.id;
  if s.event_id is not null then select * into v_event from public.events where id=s.event_id and team_id=s.team_id; end if;
  if v_event.id is null then select * into v_event from public.events e where e.team_id=s.team_id and e.connected_day_key=v_day_key order by e.created_at limit 1; end if;
  if v_event.id is null and v_circuit_id is not null then
    select e.* into v_event from public.events e
    where e.team_id=s.team_id and e.circuit_id=v_circuit_id and e.date is not null and v_event_date between e.date and coalesce(e.end_date,e.date)
    order by case when exists(select 1 from public.event_cars ec where ec.team_id=s.team_id and ec.event_id=e.id and ec.car_id=s.car_id) then 0 else 1 end, case when coalesce(e.notes,'') like '%[AUTO-CONNECTED]%' then 1 else 0 end, e.date desc, e.created_at limit 1;
  end if;
  v_event_name := 'Test - '||coalesce(v_circuit_name,nullif(trim(s.track_name),''),'Sessione connessa')||' - '||to_char(v_event_date,'DD/MM/YYYY');
  if v_event.id is null then select * into v_event from public.events e where e.team_id=s.team_id and e.date=v_event_date and e.name=v_event_name and coalesce(e.notes,'') like '%[AUTO-CONNECTED]%' order by e.created_at limit 1; end if;
  if v_event.id is not null and coalesce(v_event.notes,'') like '%[AUTO-CONNECTED]%' and v_event.connected_day_key is null then
    begin update public.events set connected_day_key=v_day_key where id=v_event.id and connected_day_key is null returning * into v_event;
    exception when unique_violation then select * into v_event from public.events e where e.team_id=s.team_id and e.connected_day_key=v_day_key order by e.created_at limit 1; end;
  end if;
  if v_event.id is null then
    if not p_force then update public.connected_sessions set reconciliation_status='needs_review',reconciliation_message='Nessun evento compatibile trovato' where id=s.id; return jsonb_build_object('reconciled',false,'needs_review',true,'day_group_key',v_day_key); end if;
    insert into public.events(team_id,date,end_date,name,notes,circuit_id,hours_total_event,connected_day_key) values(s.team_id,v_event_date,v_event_date,v_event_name,'[AUTO-CONNECTED] Creato automaticamente da Mezzi connessi.',v_circuit_id,0,v_day_key) on conflict (team_id,connected_day_key) where connected_day_key is not null do nothing returning * into v_event;
    if found then v_created_event := true; else select * into v_event from public.events e where e.team_id=s.team_id and e.connected_day_key=v_day_key order by e.created_at limit 1; end if;
  end if;
  insert into public.event_cars(team_id,event_id,car_id,status,notes) values(s.team_id,v_event.id,s.car_id,'in_corso','Associato automaticamente da Mezzi connessi') on conflict(event_id,car_id) do update set team_id=excluded.team_id returning * into v_event_car;
  select * into v_event_session from public.event_sessions es where es.connected_session_id=s.id;
  if v_event_session.id is null then insert into public.event_sessions(team_id,event_id,name,session_type,starts_at,ends_at,notes,connected_session_id,source) values(s.team_id,v_event.id,'Turno automatico '||to_char(s.started_at at time zone 'Europe/Rome','HH24:MI'),'test',coalesce(s.track_entry_at,s.started_at),coalesce(s.track_exit_at,s.ended_at),'Creato dalla sessione device '||s.id,s.id,'connected') returning * into v_event_session; end if;
  v_minutes := greatest(0,round(coalesce(nullif(s.track_seconds,0),s.engine_seconds,0)/60.0)::integer);
  if coalesce(s.track_seconds,s.engine_seconds,0)>0 and v_minutes=0 then v_minutes:=1; end if;
  select avg(l.lap_time_seconds) into v_avg_lap from public.connected_session_laps l where l.connected_session_id=s.id and l.lap_time_seconds is not null;
  select d.default_driver_id into v_default_driver_id from public.connected_devices d where d.id=s.device_id and d.team_id=s.team_id;
  v_note := 'Origine: Mezzi connessi. Tempo motore: '||round(coalesce(s.engine_seconds,0),1)||' s; tempo pista: '||round(coalesce(s.track_seconds,0),1)||' s.';
  select * into v_turn from public.event_car_turns t where t.connected_session_id=s.id;
  if v_turn.id is null then insert into public.event_car_turns(team_id,event_car_id,event_session_id,minutes,laps,notes,driver_id,fuel_start_liters,fuel_end_liters,created_by_team_user_id,recorded_at,connected_session_id,hours_source) values(s.team_id,v_event_car.id,v_event_session.id,v_minutes,coalesce(s.laps_count,0),v_note,v_default_driver_id,0,0,null,coalesce(s.track_entry_at,s.started_at),s.id,'connected') returning * into v_turn;
  else update public.event_car_turns set event_car_id=v_event_car.id,event_session_id=v_event_session.id,minutes=v_minutes,laps=coalesce(s.laps_count,0),notes=v_note,recorded_at=coalesce(s.track_entry_at,s.started_at),hours_source='connected' where id=v_turn.id returning * into v_turn; end if;
  insert into public.event_car_turn_metrics(team_id,turn_id,event_id,event_car_id,best_lap_ms,avg_lap_ms,technical_notes) values(s.team_id,v_turn.id,v_event.id,v_event_car.id,case when s.best_lap_seconds is null then null else round(s.best_lap_seconds*1000)::integer end,case when v_avg_lap is null then null else round(v_avg_lap*1000)::integer end,'Sessione automatica. V-max: '||coalesce(s.max_speed::text,'n/d')||'; RPM max: '||coalesce(s.max_rpm::text,'n/d')||'.') on conflict(turn_id) do update set event_id=excluded.event_id,event_car_id=excluded.event_car_id,best_lap_ms=excluded.best_lap_ms,avg_lap_ms=excluded.avg_lap_ms,technical_notes=excluded.technical_notes,updated_at=now();
  update public.connected_sessions set event_id=v_event.id,event_car_id=v_event_car.id,event_session_id=v_event_session.id,event_car_turn_id=v_turn.id,day_group_key=v_day_key,reconciliation_status='reconciled',reconciled_at=now(),reconciliation_message=case when v_created_event then 'Evento giornata creato automaticamente' else 'Collegata al weekend/evento esistente' end where id=s.id;
  return jsonb_build_object('reconciled',true,'duplicate',false,'event_created',v_created_event,'event_id',v_event.id,'event_car_id',v_event_car.id,'event_session_id',v_event_session.id,'turn_id',v_turn.id,'circuit_id',v_circuit_id,'day_group_key',v_day_key);
exception when others then update public.connected_sessions set reconciliation_status='failed',reconciliation_message=left(sqlerrm,500) where id=p_session; raise;
end;
$function$;

create trigger ci_default_driver before insert or update of connected_session_id,driver_id on public.event_car_turns
 for each row execute function public.apply_connected_default_driver_to_turn();
create trigger ci_hybrid_overlap before insert or update of started_at,ended_at,source on public.connected_sessions
 for each row execute function public.guard_hybrid_session_overlap();
-- Actual normal automatic reconciliation, not the earlier stub.
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001';
 car uuid:='00000000-0000-0000-0000-000000000101';
 d uuid:='00000000-0000-0000-0000-000000000111';
 actor uuid:='00000000-0000-0000-0000-000000000701';
 t timestamptz:='2026-06-24 10:00:00+00';
 h text:=encode(extensions.digest('ci-real-baseline-reconcile-2026-06-24','sha256'),'hex');
 r jsonb;s uuid;tr uuid;before_car numeric;old_count bigint;
begin
 update public.connected_devices set default_driver_id=actor where id=d;
 select hours into before_car from public.cars where id=car;
 select count(*) into old_count from public.event_car_turns;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,
 public.ci_payload(t,h,h)||jsonb_build_object('track_name','Parity test circuit'));
 if r->>'duplicate' is distinct from 'false' or r->>'reconciliation_status' is distinct from 'reconciled'
 then raise exception 'Real baseline reconciliation failed: %',r;end if;
 s:=(r->>'session_id')::uuid;tr:=(r->>'turn_id')::uuid;
 if not exists(select 1 from public.event_car_turns where id=tr and connected_session_id=s and driver_id=actor and minutes=5 and laps=1 and hours_source='connected')
 or (select count(*) from public.event_car_turns)<>old_count+1
 or abs((select hours from public.cars where id=car)-before_car-300/3600.0)>0.000000001
 or exists(select 1 from public.manual_turn_hour_movements where turn_id=tr)
 then raise exception 'Real baseline reconciliation duplicated hours or lost linkage';end if;
 r:=public.reconcile_connected_session(s,true);
 if r->>'duplicate' is distinct from 'true' or r->>'turn_id' is distinct from tr::text then raise exception 'Baseline repeat reconciliation failed: %',r;end if;
 -- Existing fallback data and overlapping logger data cannot coexist.
 begin
  insert into public.connected_sessions(team_id,device_id,car_id,started_at,ended_at,source,activity_type)
   values(a,d,car,t+interval '1 minute',t+interval '2 minutes','smartphone_fallback','track');
  raise exception 'Hybrid overlap accepted';
 exception when raise_exception then
  if sqlerrm not like 'Conflitto sessione ibrida:%' then raise;end if;
 end;
 -- Check actual baseline permission logic against explicit actor implementation.
 perform set_config('ci.actor',actor::text,true);
 if public.has_team_permission(a,'events.edit') is distinct from public.manual_aim_actor_permission(a,actor,'events.edit') then raise exception 'Owner permission parity failed';end if;
 perform set_config('ci.actor','00000000-0000-0000-0000-000000000865',true);
 if public.has_team_permission(a,'events.edit') is distinct from public.manual_aim_actor_permission(a,auth.uid(),'events.edit')
 or public.has_team_permission(a,'events.view') is distinct from public.manual_aim_actor_permission(a,auth.uid(),'events.view') then raise exception 'Reader permission parity failed';end if;
end $$;
select 'PASS selected production function parity, actual ordinary reconciliation, default driver, overlap and permission parity' as result;

-- Test direct client grants in the fixture (production uses its own RLS).
grant select,insert,update,delete on public.event_car_turns to authenticated;
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
select set_config('ci.projection_id',(select event_car_turn_id::text from public.connected_sessions where started_at='2026-06-24 10:00:00+00' and source='external_logger' limit 1),false);
set role authenticated;
do $$
declare t public.event_car_turns%rowtype;
begin
 select * into t from public.event_car_turns where id=current_setting('ci.projection_id')::uuid;
 if t.id is null then raise exception 'Missing actual automatic turn for role test';end if;
 begin
  insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at,connected_session_id)
   values(gen_random_uuid(),t.team_id,t.event_car_id,'connected',t.minutes,t.recorded_at,t.connected_session_id);
  raise exception 'Browser fabricated official turn';
 exception when insufficient_privilege then
  if sqlerrm not like 'Manual ledger review: creazione turno automatico%' then raise;end if;
 end;
 begin
  update public.event_car_turns set connected_session_id=null where id=t.id;
  raise exception 'Browser removed official link';
 exception when insufficient_privilege then
  if sqlerrm not like 'Manual ledger review: collegamento automatico%' then raise;end if;
 end;
 begin
  delete from public.event_car_turns where id=t.id;
  raise exception 'Browser deleted official turn';
 exception when insufficient_privilege then
  if sqlerrm not like 'Manual ledger review: cancellazione turno automatico%' then raise;end if;
 end;
 update public.event_car_turns set notes='authenticated annotation' where id=t.id;
 if not exists(select 1 from public.event_car_turns where id=t.id and notes='authenticated annotation') then raise exception 'Permitted notes update failed';end if;
end $$;
reset role;
-- Anonymous Bridge transport can still call the trusted definer RPC, which
-- creates official turns through the actual baseline reconciliation function.
set role anon;
select set_config('ci.actor','',false);
do $$
declare t timestamptz:='2026-06-25 10:00:00+00';h text:=repeat('d1',32);r jsonb;
begin
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,
 public.ci_payload(t,h,h)||jsonb_build_object('track_name','Parity test circuit'));
 if r->>'duplicate' is distinct from 'false' or r->>'reconciliation_status' is distinct from 'reconciled'
 then raise exception 'Trusted anonymous transport failed: %',r;end if;
end $$;
reset role;
revoke select,insert,update,delete on public.event_car_turns from authenticated;
select 'PASS client projection write guard and trusted Bridge transport' as result;
