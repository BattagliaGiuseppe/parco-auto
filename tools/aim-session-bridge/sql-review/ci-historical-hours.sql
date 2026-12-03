\set ON_ERROR_STOP on
-- Run after ci-assertions.sql on the same disposable database.
alter table public.cars add column hours numeric default 0, add column total_hours numeric default 0;
create table public.components (
 id uuid primary key,team_id uuid not null,car_id uuid,is_active boolean,created_at timestamptz,
 last_maintenance_date date,hours numeric default 0,life_hours numeric default 0,work_hours numeric default 0
);
create table public.car_components (
 id uuid primary key,team_id uuid not null,car_id uuid,component_id uuid,mounted_at timestamptz,
 installed_at timestamptz,created_at timestamptz,removed_at timestamptz,hours_used numeric default 0
);
create table public.connected_hour_ledger (
 id uuid primary key default gen_random_uuid(),team_id uuid,connected_session_id uuid,car_id uuid,
 hours_delta numeric,metadata jsonb,reversed_at timestamptz
);
\ir p2_9_5_3_4_historical_hours_candidate.sql
-- Historical engine, replacement engine, foreign-team component.
insert into public.components(id,team_id,car_id,is_active,created_at,last_maintenance_date) values
 ('00000000-0000-0000-0000-000000000301','00000000-0000-0000-0000-000000000001',null,true,'2026-04-10','2026-05-23'),
 ('00000000-0000-0000-0000-000000000302','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000101',true,'2026-04-10','2026-04-16'),
 ('00000000-0000-0000-0000-000000000303','00000000-0000-0000-0000-000000000002',null,true,'2026-04-10',null);
insert into public.car_components(id,team_id,car_id,component_id,mounted_at,removed_at) values
 ('00000000-0000-0000-0000-000000000401','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000101','00000000-0000-0000-0000-000000000301','2026-05-26','2026-08-30'),
 ('00000000-0000-0000-0000-000000000402','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000101','00000000-0000-0000-0000-000000000302','2026-08-30',null);
do $$
declare t timestamptz:='2026-06-14 12:00:00+00'; hash text:=repeat('e',64); p jsonb; r jsonb; sid uuid; h numeric:=1651.617/3600.0;
begin
 p:=public.ci_payload(t,hash,hash)||jsonb_build_object('engine_seconds',1651.617,'track_seconds',1657.722,'ended_at',t+interval '1657.722 seconds');
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,hash),'aim-xrk:'||hash,p);
 sid:=(r->>'session_id')::uuid;
 if r->>'duplicate'<>'false' or abs((r->>'hours_applied')::numeric-h)>0.000000001 then raise exception 'Incorrect hours result'; end if;
 if (select count(*) from public.connected_hour_ledger where connected_session_id=sid)<>1 then raise exception 'Ledger missing';end if;
 if not exists(select 1 from public.connected_hour_ledger where connected_session_id=sid and metadata->'component_ids'=jsonb_build_array('00000000-0000-0000-0000-000000000301'::uuid) and metadata->'mount_ids'=jsonb_build_array('00000000-0000-0000-0000-000000000401'::uuid)) then raise exception 'Wrong ledger attribution'; end if;
 if not exists(select 1 from public.components where id='00000000-0000-0000-0000-000000000301' and abs(hours-h)<0.000000001 and abs(life_hours-h)<0.000000001 and abs(work_hours-h)<0.000000001) then raise exception 'Wrong historical engine hours'; end if;
 if exists(select 1 from public.components where id<>'00000000-0000-0000-0000-000000000301' and hours<>0) then raise exception 'Current or foreign component charged'; end if;
 if not exists(select 1 from public.car_components where id='00000000-0000-0000-0000-000000000401' and abs(hours_used-h)<0.000000001) then raise exception 'Wrong historical mount hours';end if;
 if (select hours_used from public.car_components where id='00000000-0000-0000-0000-000000000402')<>0 then raise exception 'Replacement mount charged';end if;
 if public.apply_connected_session_hours(sid)<>0 then raise exception 'Repeat hours application not blocked';end if;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-B-key',public.ci_identity(t,hash),'aim-xrk:'||hash,p);
 if r->>'duplicate'<>'true' then raise exception 'Duplicate not recognized';end if;
 -- Later service: fail closed and roll back all writes.
 update public.components set last_maintenance_date='2026-08-31' where id='00000000-0000-0000-0000-000000000301';
 t:=t+interval '2 hours';hash:=repeat('f',64);
 perform public.ci_expect_block('fixture-team1-bridge-A-key',public.ci_identity(t,hash),'aim-xrk:'||hash,public.ci_payload(t,hash,hash),'revisione successiva');
 if (select count(*) from public.connected_hour_ledger)<>1 or abs((select hours from public.cars where id='00000000-0000-0000-0000-000000000101')-h)>0.000000001 then raise exception 'Blocked or repeated request changed counters';end if;
end $$;
select 'PASS historical component attribution, ledger snapshot, repeat and post-service guard' as result;
