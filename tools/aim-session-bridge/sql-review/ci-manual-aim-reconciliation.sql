\set ON_ERROR_STOP on
-- Extend only the disposable fixture, preserving the preceding regression tests.
alter table public.events add column circuit_id uuid;
alter table public.event_car_turns add column event_session_id uuid, add column laps integer,
 add column notes text, add column driver_id uuid, add column fuel_start_liters numeric;
alter table public.connected_sessions add column event_car_id uuid, add column event_session_id uuid,
 add column reconciled_at timestamptz, add column day_group_key text;
create table public.event_sessions(id uuid primary key default gen_random_uuid(),team_id uuid,event_id uuid,
 name text,session_type text,starts_at timestamptz,ends_at timestamptz,notes text,connected_session_id uuid,source text);
create table public.event_car_turn_metrics(team_id uuid,turn_id uuid primary key,event_id uuid,event_car_id uuid,
 best_lap_ms integer,avg_lap_ms integer,updated_at timestamptz default now());
create table public.app_permissions(code text primary key);
create table public.team_users(id uuid primary key,team_id uuid,auth_user_id uuid,role text,is_active boolean,created_at timestamptz default now());
create table public.team_user_permissions(team_user_id uuid,permission_code text,is_allowed boolean,primary key(team_user_id,permission_code));
create table public.role_permissions(role text,permission_code text,primary key(role,permission_code));
insert into public.app_permissions values('devices.view'),('events.view'),('devices.edit'),('events.edit');
insert into public.team_users(id,team_id,auth_user_id,role,is_active) values
 ('00000000-0000-0000-0000-000000000801','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000701','owner',true);
\ir p2_9_5_3_4_reconciliation_intent_candidate.sql
\ir p2_9_5_3_4_reconciliation_apply_candidate.sql
\ir p2_9_5_3_4_reconciliation_ingest_candidate.sql
-- The earlier resolver double returned the key as bridge_id. Use the actual
-- credential-derived fixture bridge UUID, matching the production contract.
alter function public.resolve_connected_bridge_route(text,jsonb) rename to ci_resolve_legacy;
create function public.resolve_connected_bridge_route(p_key text,p_identity jsonb)
returns jsonb language sql as $$
 select public.ci_resolve_legacy(p_key,p_identity)||jsonb_build_object('bridge_id',
 (select bridge_id from public.connected_bridge_keys where key_hash=encode(extensions.digest(p_key,'sha256'),'hex') limit 1))
$$;
create or replace function public.has_team_permission(p_team uuid,p_permission text)
returns boolean language sql stable security definer set search_path=pg_catalog,public as $$
 select public.manual_aim_actor_permission(p_team,auth.uid(),p_permission)
$$;
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001';
 car uuid:='00000000-0000-0000-0000-000000000101';
 e uuid:='00000000-0000-0000-0000-000000000811';
 ec uuid:='00000000-0000-0000-0000-000000000812';
 tr uuid:='00000000-0000-0000-0000-000000000813';
 actor uuid:='00000000-0000-0000-0000-000000000701';
 motor uuid:='00000000-0000-0000-0000-000000000301';
 t timestamptz:='2026-06-18 10:00:00+00';
 h text:=repeat('6',64); r jsonb; j uuid; i uuid; s uuid; n bigint; before_car numeric; before_motor numeric; original jsonb;
begin
 insert into public.events(id,team_id,date,end_date) values(e,a,'2026-06-18','2026-06-18');
 insert into public.event_cars values(ec,a,e,car);
 select hours into before_car from public.cars where id=car;
 select hours into before_motor from public.components where id=motor;
 insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at,notes,driver_id,fuel_start_liters)
 values(tr,a,ec,'turn',30,t,'preserve me',actor,12);
 select to_jsonb(x) into original from public.event_car_turns x where x.id=tr;
 select count(*) into n from public.connected_sessions;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Expected review: %',r;end if;
 select id into j from public.connected_bridge_import_attempts where source_sha256=h and review_snapshot is not null;
 if j is null then raise exception 'Missing review snapshot';end if;
 perform set_config('ci.actor','00000000-0000-0000-0000-000000000799',true);
 begin
  perform public.authorize_manual_aim_reconciliation(j,tr,'unauthorized');
  raise exception 'Unexpected authorization';
 exception when insufficient_privilege then null;
 end;
 -- Team membership in a different team must not authorize this turn.
 insert into public.team_users(id,team_id,auth_user_id,role,is_active) values
 (gen_random_uuid(),'00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000799','owner',true);
 begin
  perform public.authorize_manual_aim_reconciliation(j,tr,'other team');
  raise exception 'Cross-team approval accepted';
 exception when insufficient_privilege then null;
 end;
 -- A user with devices.edit alone must not replace event hours.
 insert into public.team_users(id,team_id,auth_user_id,role,is_active) values
 (gen_random_uuid(),a,'00000000-0000-0000-0000-000000000799','ci_device_only',true);
 insert into public.role_permissions values('ci_device_only','devices.edit');
 begin
  perform public.authorize_manual_aim_reconciliation(j,tr,'single permission');
  raise exception 'Single-permission approval accepted';
 exception when insufficient_privilege then null;
 end;
 perform set_config('ci.actor',actor::text,true);
 i:=public.authorize_manual_aim_reconciliation(j,tr,'same session verified');
 -- A second approval for the same operation must be rejected.
 begin
  perform public.authorize_manual_aim_reconciliation(j,tr,'competing approval');
  raise exception 'Competing approval accepted';
 exception when raise_exception then
  if sqlerrm not like 'Reconciliation review: autorizzazione già presente%' then raise;end if;
 end;
 -- Explicit expiry cannot be bypassed by retrying the original file.
 update public.manual_aim_reconciliation_intents set created_at=clock_timestamp()-interval '25 hours' where id=i;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' or (select count(*) from public.connected_sessions)<>n then raise exception 'Expired approval accepted: %',r;end if;
 i:=public.authorize_manual_aim_reconciliation(j,tr,'renewed after expiry');
 if (select hours from public.cars where id=car) is distinct from before_car+0.5 then raise exception 'Authorization changed hours';end if;
 -- Force failure in historical attribution after reversal. The reversal itself
 -- checks maintenance against recording time; this date is before that time.
 update public.components set last_maintenance_date='2026-06-19' where id=motor;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'historical_hours_review' then raise exception 'Expected post-reversal rejection: %',r;end if;
 if (select count(*) from public.connected_sessions)<>n or exists(select 1 from public.manual_turn_hour_reversals where turn_id=tr)
 or exists(select 1 from public.manual_aim_reconciliation_receipts where intent_id=i)
 or (select hours from public.cars where id=car) is distinct from before_car+0.5
 or (select to_jsonb(x) from public.event_car_turns x where x.id=tr) is distinct from original
 then raise exception 'Atomic rollback failed';end if;
 update public.components set last_maintenance_date='2026-05-23' where id=motor;
 update public.team_users set is_active=false where auth_user_id=actor;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Revoked approver accepted';end if;
 update public.team_users set is_active=true where auth_user_id=actor;
 -- Real Bridge retry has no human auth.uid().
 perform set_config('ci.actor','',true);
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'false' or r->>'reconciliation_status' is distinct from 'reconciled' then raise exception 'Approved import failed: %',r;end if;
 s:=(r->>'session_id')::uuid;
 if (select count(*) from public.connected_sessions)<>n+1
 or abs((select hours from public.cars where id=car)-before_car-300/3600.0)>0.000000001
 or abs((select hours from public.components where id=motor)-before_motor-300/3600.0)>0.000000001
 or not exists(select 1 from public.event_car_turns where id=tr and connected_session_id=s and minutes=5 and laps=1 and notes='preserve me' and driver_id=actor and fuel_start_liters=12)
 or not exists(select 1 from public.manual_aim_reconciliation_receipts where intent_id=i and session_id=s and original_turn=original)
 or not exists(select 1 from public.manual_turn_hour_reversals where turn_id=tr and actor_user_id=actor)
 then raise exception 'Approved reconciliation accounting or preservation mismatch';end if;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'true' or (select count(*) from public.manual_aim_reconciliation_receipts where intent_id=i)<>1 then raise exception 'Duplicate approval replay';end if;
 if has_function_privilege('authenticated','public.apply_manual_aim_reconciliation(uuid,uuid)','execute')
 or has_function_privilege('anon','public.authorize_manual_aim_reconciliation(uuid,uuid,text)','execute')
 or has_table_privilege('authenticated','public.manual_aim_reconciliation_receipts','insert') then raise exception 'Reconciliation privileges too broad';end if;
end $$;
select 'PASS approved reconciliation, rollback, permission boundaries, expiry and renewal, preservation, duplicate and private privileges' as result;
