-- Only for disposable PostgreSQL CI; never execute on production.
\set ON_ERROR_STOP on
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create schema extensions;
create extension pgcrypto with schema extensions;

create table public.connected_devices (
 id uuid primary key, team_id uuid not null, status text not null,
 session_authority text not null, acquisition_mode text not null, last_seen_at timestamptz
);
create table public.cars (id uuid primary key, team_id uuid not null);
create table public.circuits (id uuid primary key, team_id uuid not null);
create table public.events(id uuid primary key,team_id uuid not null,date date,end_date date);
create table public.event_cars(id uuid primary key,team_id uuid not null,event_id uuid not null,car_id uuid not null);
create table public.event_car_turns(id uuid primary key,team_id uuid not null,event_car_id uuid not null,connected_session_id uuid,hours_source text,minutes integer,recorded_at timestamptz);
create table public.connected_ingest_batches (
 id uuid primary key default gen_random_uuid(), team_id uuid not null,
 device_id uuid not null references public.connected_devices(id), external_batch_id text not null,
 payload_hash text, status text not null, points_count integer, raw_storage_path text,
 metadata jsonb, received_at timestamptz default now(), processed_at timestamptz, error_message text,
 unique(device_id,external_batch_id)
);
create table public.connected_sessions (
 id uuid primary key default gen_random_uuid(), team_id uuid not null,
 device_id uuid not null references public.connected_devices(id), car_id uuid not null references public.cars(id),
 ingest_batch_id uuid unique references public.connected_ingest_batches(id), detected_circuit_id uuid,
 track_name text, detection_confidence numeric, started_at timestamptz, ended_at timestamptz,
 engine_on_at timestamptz, engine_off_at timestamptz, engine_seconds numeric, track_seconds numeric,
 laps_count integer, best_lap_seconds numeric, max_speed numeric,max_rpm numeric,status text,source text,
 raw_storage_path text,metadata jsonb,gps_latitude numeric,gps_longitude numeric,
 track_entry_at timestamptz,track_exit_at timestamptz,activity_type text,
 reconciliation_status text,reconciliation_message text,event_id uuid,event_car_turn_id uuid
);
create table public.connected_session_laps (
 team_id uuid,connected_session_id uuid references public.connected_sessions(id),lap_number integer,
 lap_time_seconds numeric,sector_times jsonb,max_speed numeric,started_at timestamptz,ended_at timestamptz,metadata jsonb
);
create table public.ci_hours_calls (session_id uuid references public.connected_sessions(id), called_at timestamptz default now());
-- Deliberately do not make this counter unique: a repeated application must be visible.
create function public.apply_connected_session_hours(p_session_id uuid) returns numeric language plpgsql as $$
begin
 perform pg_sleep(0.7);
 insert into public.ci_hours_calls(session_id) values(p_session_id);
 return 0.1;
end $$;
create function public.reconcile_connected_session(p_session uuid,p_force boolean) returns jsonb language sql as $$
 select '{"reconciled":true}'::jsonb
$$;
create function public.detect_connected_circuit(uuid,numeric,numeric) returns jsonb language sql as $$
 select '{"matched":false}'::jsonb
$$;
insert into public.cars values
 ('00000000-0000-0000-0000-000000000101','00000000-0000-0000-0000-000000000001'),
 ('00000000-0000-0000-0000-000000000102','00000000-0000-0000-0000-000000000001'),
 ('00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-000000000002');
insert into public.connected_devices(id,team_id,status,session_authority,acquisition_mode) values
 ('00000000-0000-0000-0000-000000000111','00000000-0000-0000-0000-000000000001','active','external_logger','hybrid'),
 ('00000000-0000-0000-0000-000000000112','00000000-0000-0000-0000-000000000001','active','external_logger','hybrid'),
 ('00000000-0000-0000-0000-000000000211','00000000-0000-0000-0000-000000000002','active','external_logger','hybrid');
-- Test double for resolver only. The real routed ingest is loaded from the historical migration.
create function public.resolve_connected_bridge_route(p_key text,p_identity jsonb) returns jsonb language plpgsql as $$
declare t uuid; d uuid; c uuid; bridge text;
begin
 if p_key in ('fixture-team1-bridge-A-key','fixture-team1-bridge-B-key','fixture-team1-conflict-key') then
  t:='00000000-0000-0000-0000-000000000001'; d:='00000000-0000-0000-0000-000000000111'; c:='00000000-0000-0000-0000-000000000101';
  if p_key='fixture-team1-conflict-key' then d:='00000000-0000-0000-0000-000000000112';c:='00000000-0000-0000-0000-000000000102';end if;
 elsif p_key='fixture-team2-bridge-A-key' then
  t:='00000000-0000-0000-0000-000000000002';d:='00000000-0000-0000-0000-000000000211';c:='00000000-0000-0000-0000-000000000201';
 else
  return '{"status":"blocked","safe_to_ingest":false,"reason_code":"fixture_invalid_key"}'::jsonb;
 end if;
 return jsonb_build_object('status','resolved','safe_to_ingest',true,'team_id',t,'resolved_device_id',d,'resolved_car_id',c,'bridge_id',p_key,'reason_code','fixture');
end $$;

create function public.ci_payload(p_start timestamptz,p_raw text,p_canonical text) returns jsonb language sql as $$
 select jsonb_build_object('started_at',p_start,'ended_at',p_start+interval '6 minutes',
 'track_seconds',300,'engine_seconds',300,'laps_count',1,
 'laps',jsonb_build_array(jsonb_build_object('lap_number',1,'lap_time_seconds',100)),
 'metadata',jsonb_build_object('date_validation',jsonb_build_object('status','validated','official_ingest_ready',true),
 'production_import_policy',jsonb_build_object('id','aim_track_session_strict_v1','status','ready','automatic_official_ingest',true),
 'source_file_sha256',p_raw,'canonical_xrk_sha256',p_canonical,'logger_serial','fixture-logger'));
$$;
create function public.ci_identity(p_start timestamptz,p_raw text) returns jsonb language sql as $$
 select jsonb_build_object('session_started_at',p_start,'file_sha256',p_raw,'external_device_id','fixture-logger','provider','aim_race_studio')
$$;
