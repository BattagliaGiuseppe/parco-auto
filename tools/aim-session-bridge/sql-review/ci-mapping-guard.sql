\set ON_ERROR_STOP on
-- Selected production mapping schema and constraints; disposable CI only.
alter table public.connected_devices add column car_id uuid,add column routing_mode text default 'fixed_car',
 add column serial_number text,add column external_device_id text,add column created_at timestamptz default now();
create table public.connected_bridge_devices(
 id uuid primary key default gen_random_uuid(),team_id uuid not null,bridge_id uuid not null,device_id uuid not null,
 enabled boolean not null default true,metadata jsonb not null default '{}',unique(bridge_id,device_id));
create table public.connected_routing_observations(
 id uuid primary key default gen_random_uuid(),team_id uuid not null,bridge_id uuid not null,
 provider text not null default 'aim_race_studio',file_sha256 text not null check(file_sha256~'^[0-9a-f]{64}$'),
 session_started_at timestamptz not null,identity jsonb not null default '{}',
 status text not null check(status in ('resolved','needs_mapping','conflict','blocked')),
 resolved_device_id uuid,resolved_car_id uuid,reason_code text not null,message text,
 resolution_basis text[] not null default '{}',resolved_at timestamptz,unique(bridge_id,file_sha256));
create table public.connected_vehicle_aliases(
 id uuid primary key default gen_random_uuid(),team_id uuid not null,provider text not null,
 alias_type text not null check(alias_type in ('vehicle_profile','vehicle_name','chassis','custom')),
 alias_value text not null,alias_normalized text not null,car_id uuid not null,valid_from timestamptz not null,valid_to timestamptz,
 source text not null check(source in ('manual','bridge_setup','resolver','migration','api')),
 metadata jsonb not null default '{}',check(valid_to is null or valid_to>valid_from));
create table public.connected_device_car_assignments(
 id uuid primary key default gen_random_uuid(),team_id uuid not null,device_id uuid not null,car_id uuid not null,
 valid_from timestamptz not null,valid_to timestamptz,source text not null check(source in ('manual','bridge_setup','resolver','migration','api')),
 metadata jsonb not null default '{}',check(valid_to is null or valid_to>valid_from));
create function public.normalize_connected_routing_text(p_value text) returns text language sql immutable set search_path=public as $$
 select nullif(lower(btrim(coalesce(p_value,''))),'');
$$;
\ir p2_9_5_3_4_mapping_guard_candidate.sql
-- Mirror the baseline RPC grants (new fixture function otherwise defaults to PUBLIC).
revoke all on function public.apply_connected_routing_mapping(uuid,uuid,uuid,uuid,boolean) from public,anon;
grant execute on function public.apply_connected_routing_mapping(uuid,uuid,uuid,uuid,boolean) to authenticated;
update public.connected_devices set car_id='00000000-0000-0000-0000-000000000101',created_at='2026-01-01' where id='00000000-0000-0000-0000-000000000111';
insert into public.connected_routing_observations(id,team_id,bridge_id,file_sha256,session_started_at,identity,status,reason_code)
 values ('00000000-0000-0000-0000-000000000871','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000501',repeat('1',64),'2026-06-26', '{"vehicle_profile":"CI Car","external_device_id":"ci-logger"}','needs_mapping','unknown_vehicle');
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
do $$
declare a uuid:='00000000-0000-0000-0000-000000000001';b uuid:='00000000-0000-0000-0000-000000000501';
 o uuid:='00000000-0000-0000-0000-000000000871';c uuid:='00000000-0000-0000-0000-000000000101';
 d uuid:='00000000-0000-0000-0000-000000000111';r jsonb;st text;
begin
 foreach st in array array['resolved','blocked'] loop
  update public.connected_routing_observations set status=st where id=o;
  begin
   perform public.apply_connected_routing_mapping(a,o,c,d,false);
   raise exception 'Disallowed observation accepted';
  exception when raise_exception then
   if sqlerrm not like 'Mapping non consentito per lo stato%' then raise;end if;
  end;
 end loop;
 update public.connected_routing_observations set status='needs_mapping' where id=o;
 update public.connected_bridges set status='suspended' where id=b;
 begin
  perform public.apply_connected_routing_mapping(a,o,c,d,false);
  raise exception 'Suspended bridge accepted';
 exception when raise_exception then
  if sqlerrm not like 'Mapping non consentito: bridge non attivo%' then raise;end if;
 end;
 update public.connected_bridges set status='active' where id=b;
 begin
  perform public.apply_connected_routing_mapping(a,o,'00000000-0000-0000-0000-000000000201',d,false);
  raise exception 'Foreign car accepted';
 exception when raise_exception then
  if sqlerrm not like 'Vettura non valida%' then raise;end if;
 end;
 begin
  perform public.apply_connected_routing_mapping(a,o,c,'00000000-0000-0000-0000-000000000211',false);
  raise exception 'Foreign logger accepted';
 exception when raise_exception then
  if sqlerrm not like 'Logger non valido%' then raise;end if;
 end;
 if exists(select 1 from public.connected_bridge_devices) or exists(select 1 from public.connected_vehicle_aliases) then raise exception 'Denied mapping mutated tables';end if;
end $$;
set role authenticated;
do $$
declare a uuid:='00000000-0000-0000-0000-000000000001';
 o uuid:='00000000-0000-0000-0000-000000000871';c uuid:='00000000-0000-0000-0000-000000000101';
 d uuid:='00000000-0000-0000-0000-000000000111';r jsonb;
begin
 perform set_config('ci.actor','00000000-0000-0000-0000-000000000865',true);
 begin
  perform public.apply_connected_routing_mapping(a,o,c,d,false);
  raise exception 'Read-only operator accepted';
 exception when raise_exception then
  if sqlerrm not like 'Permesso devices.edit%' then raise;end if;
 end;
 perform set_config('ci.actor','00000000-0000-0000-0000-000000000701',true);
 r:=public.apply_connected_routing_mapping(a,o,c,d,false);
 if r->>'ok' is distinct from 'true' or r->>'safe_to_ingest' is distinct from 'false'
 or r->>'status' is distinct from 'mapping_configured_retry_required'
 then raise exception 'Mapping skipped mandatory resolver retry: %',r;end if;
end $$;
reset role;
do $$
declare o uuid:='00000000-0000-0000-0000-000000000871';d uuid:='00000000-0000-0000-0000-000000000111';
begin
 if not exists(select 1 from public.connected_routing_observations where id=o and status='needs_mapping' and resolved_device_id=d and resolved_at is null and reason_code='mapping_configured_retry_required')
 or (select count(*) from public.connected_bridge_devices where device_id=d and enabled)<>1
 or (select count(*) from public.connected_vehicle_aliases where alias_normalized='ci car')<>1
 or (select external_device_id from public.connected_devices where id=d) is distinct from 'ci-logger'
 then raise exception 'Expected mapping records missing';end if;
 if has_function_privilege('anon','public.apply_connected_routing_mapping(uuid,uuid,uuid,uuid,boolean)','execute') then raise exception 'Anonymous mapping grant';end if;
end $$;
select 'PASS mapping guard: observation states, inactive bridge, foreign targets, read-only actor and mandatory resolver retry' as result;
