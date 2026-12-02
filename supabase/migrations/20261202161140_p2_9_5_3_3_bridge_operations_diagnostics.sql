-- P2.9.5.3.3 - Operational history and bridge administration
begin;
create table public.connected_bridge_health_events (
  id uuid primary key default gen_random_uuid(),
  team_id uuid not null references public.teams(id) on delete cascade,
  bridge_id uuid not null references public.connected_bridges(id) on delete cascade,
  event_type text not null check (event_type in ('heartbeat_first','offline_inferred','reconnected','error_detected','error_cleared','version_changed','disabled','enabled','revoked')),
  occurred_at timestamptz not null default now(),
  recorded_at timestamptz not null default now(),
  detail jsonb not null default '{}'::jsonb
);
create index connected_bridge_health_events_team_idx on public.connected_bridge_health_events(team_id,occurred_at desc);
create index connected_bridge_health_events_bridge_idx on public.connected_bridge_health_events(bridge_id,occurred_at desc);
alter table public.connected_bridge_health_events enable row level security;
revoke all on public.connected_bridge_health_events from public,anon,authenticated;
grant select on public.connected_bridge_health_events to authenticated;
create policy connected_bridge_health_events_view on public.connected_bridge_health_events for select to authenticated
  using (auth.uid() is not null and public.has_team_permission(team_id,'devices.view'));
create or replace function public.record_connected_bridge_health_event()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
declare
  was_error boolean;
  is_error boolean;
begin
  if old.status is distinct from new.status then
    insert into public.connected_bridge_health_events(team_id,bridge_id,event_type,detail)
      values(new.team_id,new.id,case new.status when 'disabled' then 'disabled' when 'revoked' then 'revoked' else 'enabled' end,
      jsonb_build_object('previous_status',old.status));
  end if;
  if new.status<>'active' or new.last_heartbeat_at is null or new.last_heartbeat_at is not distinct from old.last_heartbeat_at then return new; end if;
  if old.last_heartbeat_at is null then
    insert into public.connected_bridge_health_events(team_id,bridge_id,event_type,occurred_at)
      values(new.team_id,new.id,'heartbeat_first',new.last_heartbeat_at);
  elsif new.last_heartbeat_at > old.last_heartbeat_at + interval '90 seconds' then
    insert into public.connected_bridge_health_events(team_id,bridge_id,event_type,occurred_at,detail)
      values(new.team_id,new.id,'offline_inferred',old.last_heartbeat_at+interval '90 seconds',jsonb_build_object('last_heartbeat_at',old.last_heartbeat_at)),
            (new.team_id,new.id,'reconnected',new.last_heartbeat_at,jsonb_build_object('gap_seconds',round(extract(epoch from (new.last_heartbeat_at-old.last_heartbeat_at)))));
  end if;
  if new.bridge_version is distinct from old.bridge_version and new.bridge_version is not null then
    insert into public.connected_bridge_health_events(team_id,bridge_id,event_type,occurred_at,detail)
      values(new.team_id,new.id,'version_changed',new.last_heartbeat_at,jsonb_build_object('version',new.bridge_version,'previous_version',old.bridge_version));
  end if;
  was_error := coalesce(old.runtime_state='error',false) or old.last_error_message is not null or
    case when jsonb_typeof(old.health_payload->'error_files')='number' then (old.health_payload->>'error_files')::numeric>0 else false end;
  is_error := coalesce(new.runtime_state='error',false) or new.last_error_message is not null or
    case when jsonb_typeof(new.health_payload->'error_files')='number' then (new.health_payload->>'error_files')::numeric>0 else false end;
  if is_error and (not was_error or new.last_error_message is distinct from old.last_error_message) then
    insert into public.connected_bridge_health_events(team_id,bridge_id,event_type,occurred_at,detail)
      values(new.team_id,new.id,'error_detected',new.last_heartbeat_at,jsonb_build_object('runtime_state',new.runtime_state,'error_files',new.health_payload->'error_files'));
  elsif was_error and not is_error then
    insert into public.connected_bridge_health_events(team_id,bridge_id,event_type,occurred_at)
      values(new.team_id,new.id,'error_cleared',new.last_heartbeat_at);
  end if;
  return new;
end; $$;
revoke all on function public.record_connected_bridge_health_event() from public,anon,authenticated;
create trigger connected_bridge_health_events_trigger after update of last_heartbeat_at,status on public.connected_bridges
  for each row execute function public.record_connected_bridge_health_event();
create or replace function public.set_connected_bridge_status(p_team_id uuid,p_bridge_id uuid,p_status text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare b public.connected_bridges%rowtype;
begin
  if auth.uid() is null or not public.has_team_permission(p_team_id,'devices.edit') then raise exception 'Permesso devices.edit richiesto' using errcode='42501'; end if;
  if p_status is null or p_status not in ('active','disabled') then raise exception 'Stato non valido'; end if;
  select * into b from public.connected_bridges where id=p_bridge_id and team_id=p_team_id for update;
  if not found or b.status='revoked' then raise exception 'Bridge non valido o revocato'; end if;
  if b.status is distinct from p_status then
    update public.connected_bridges
      set status=p_status,updated_at=now(),
          last_heartbeat_at=case when p_status='active' then null else last_heartbeat_at end,
          runtime_state=case when p_status='active' then null else runtime_state end,
          last_error_message=case when p_status='active' then null else last_error_message end,
          health_payload=case when p_status='active' then '{}'::jsonb else health_payload end
      where id=b.id and team_id=p_team_id;
  end if;
  return jsonb_build_object('ok',true,'bridge_id',b.id,'status',p_status);
end; $$;
revoke all on function public.set_connected_bridge_status(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.set_connected_bridge_status(uuid,uuid,text) to authenticated;
CREATE OR REPLACE FUNCTION public.touch_connected_bridge_health(p_bridge_key text, p_health jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_hash text;
  v_key public.connected_bridge_keys%rowtype;
  v_bridge public.connected_bridges%rowtype;
  v_state text;
  v_version text;
  v_machine text;
  v_error text;
  v_error_at timestamptz;
  v_payload jsonb;
begin
  if coalesce(char_length(p_bridge_key),0) < 20 then raise exception 'Bridge Key non valida'; end if;
  if p_health is null or jsonb_typeof(p_health) <> 'object' then raise exception 'Payload health non valido'; end if;

  v_hash := encode(extensions.digest(p_bridge_key,'sha256'),'hex');
  select * into v_key
    from public.connected_bridge_keys
   where key_hash=v_hash and revoked_at is null and (expires_at is null or expires_at>now())
   order by created_at desc limit 1;
  if not found then raise exception 'Credenziale bridge non valida o revocata'; end if;

  select * into v_bridge
    from public.connected_bridges
   where id=v_key.bridge_id and team_id=v_key.team_id
   for update;
  if not found then raise exception 'Bridge non trovato'; end if;
  if v_bridge.status <> 'active' then raise exception 'Bridge non attivo'; end if;

  v_state := left(nullif(btrim(coalesce(p_health->>'state','')),''),40);
  if v_state is not null and v_state not in ('starting','running','scanning','processing','idle','error','stopped') then v_state := 'error'; end if;
  v_version := left(nullif(btrim(coalesce(p_health->>'bridge_version','')),''),80);
  v_machine := left(nullif(btrim(coalesce(p_health->>'machine_name','')),''),200);
  v_error := left(nullif(btrim(coalesce(p_health->>'last_error','')),''),2000);
  begin
    v_error_at := nullif(p_health->>'last_error_at','')::timestamptz;
  exception when others then
    v_error_at := null;
  end;

  v_payload := jsonb_strip_nulls(jsonb_build_object(
    'pid', case when jsonb_typeof(p_health->'pid')='number' then p_health->'pid' else null end,
    'mode', left(nullif(btrim(coalesce(p_health->>'mode','')),''),40),
    'process_started_at', left(nullif(btrim(coalesce(p_health->>'process_started_at','')),''),64),
    'last_scan_at', left(nullif(btrim(coalesce(p_health->>'last_scan_at','')),''),64),
    'last_success_at', left(nullif(btrim(coalesce(p_health->>'last_success_at','')),''),64),
    'discovered_files', case when jsonb_typeof(p_health->'discovered_files')='number' then p_health->'discovered_files' else null end,
    'waiting_files', case when jsonb_typeof(p_health->'waiting_files')='number' then p_health->'waiting_files' else null end,
    'uploaded_files', case when jsonb_typeof(p_health->'uploaded_files')='number' then p_health->'uploaded_files' else null end,
    'error_files', case when jsonb_typeof(p_health->'error_files')='number' then p_health->'error_files' else null end,
    'needs_mapping_files', case when jsonb_typeof(p_health->'needs_mapping_files')='number' then p_health->'needs_mapping_files' else null end,
    'conflict_files', case when jsonb_typeof(p_health->'conflict_files')='number' then p_health->'conflict_files' else null end,
    'routing_blocked_files', case when jsonb_typeof(p_health->'routing_blocked_files')='number' then p_health->'routing_blocked_files' else null end,
    'policy_blocked_files', case when jsonb_typeof(p_health->'policy_blocked_files')='number' then p_health->'policy_blocked_files' else null end,
    'watch_folders_total', case when jsonb_typeof(p_health->'watch_folders_total')='number' then p_health->'watch_folders_total' else null end,
    'watch_folders_available', case when jsonb_typeof(p_health->'watch_folders_available')='number' then p_health->'watch_folders_available' else null end,
    'aim_dll_present', case when jsonb_typeof(p_health->'aim_dll_present')='boolean' then p_health->'aim_dll_present' else null end,
    'timing_provider', case when p_health->>'timing_provider' in ('auto','aim_official_dll','aim_xrk') then p_health->>'timing_provider' else null end

  ));

  update public.connected_bridge_keys set last_used_at=now() where id=v_key.id;

  update public.connected_bridges
     set last_seen_at=now(),
         last_heartbeat_at=now(),
         machine_name=coalesce(v_machine,machine_name),
         bridge_version=coalesce(v_version,bridge_version),
         runtime_state=coalesce(v_state,runtime_state),
         last_error_at=case when v_error is not null then coalesce(v_error_at,now()) else last_error_at end,
         last_error_message=case when v_error is not null then v_error else null end,
         health_payload=v_payload,
         updated_at=now()
   where id=v_bridge.id;

  return jsonb_build_object(
    'ok',true,'bridge_id',v_bridge.id,'server_time',now(),'heartbeat_contract_version','p2.9.5.3.1'
  );
end;
$function$;
revoke all on function public.touch_connected_bridge_health(text,jsonb) from public;
grant execute on function public.touch_connected_bridge_health(text,jsonb) to anon,authenticated,service_role;
commit;
