-- P2.9.5.3.1 - Bridge Health & Heartbeat
begin;

alter table public.connected_bridges
  add column if not exists last_heartbeat_at timestamptz,
  add column if not exists bridge_version text,
  add column if not exists runtime_state text,
  add column if not exists last_error_at timestamptz,
  add column if not exists last_error_message text,
  add column if not exists health_payload jsonb not null default '{}'::jsonb;

create index if not exists connected_bridges_health_idx
  on public.connected_bridges(team_id, last_heartbeat_at desc);

create or replace function public.touch_connected_bridge_health(
  p_bridge_key text,
  p_health jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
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
    'policy_blocked_files', case when jsonb_typeof(p_health->'policy_blocked_files')='number' then p_health->'policy_blocked_files' else null end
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
$$;

revoke all on function public.touch_connected_bridge_health(text,jsonb) from public;
grant execute on function public.touch_connected_bridge_health(text,jsonb) to anon, authenticated, service_role;

grant select(last_heartbeat_at,bridge_version,runtime_state,last_error_at,last_error_message,health_payload)
  on public.connected_bridges to authenticated;

commit;
