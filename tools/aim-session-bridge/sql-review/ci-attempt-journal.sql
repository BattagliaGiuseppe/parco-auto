\set ON_ERROR_STOP on
-- Isolated credential and permission fixtures; real journal and ingest SQL.
create table public.connected_bridges(id uuid primary key,team_id uuid not null,status text not null);
create table public.connected_bridge_keys(id uuid primary key default gen_random_uuid(),bridge_id uuid not null,team_id uuid not null,key_hash text not null,revoked_at timestamptz,expires_at timestamptz,created_at timestamptz default now());
insert into public.connected_bridges values
 ('00000000-0000-0000-0000-000000000501','00000000-0000-0000-0000-000000000001','active'),
 ('00000000-0000-0000-0000-000000000502','00000000-0000-0000-0000-000000000002','active');
insert into public.connected_bridge_keys(bridge_id,team_id,key_hash)
 select b.id,b.team_id,encode(extensions.digest(x.key,'sha256'),'hex')
 from public.connected_bridges b join (values
 ('00000000-0000-0000-0000-000000000501'::uuid,'fixture-team1-bridge-A-key'),
 ('00000000-0000-0000-0000-000000000501'::uuid,'fixture-team1-bridge-B-key'),
 ('00000000-0000-0000-0000-000000000502'::uuid,'fixture-team2-bridge-A-key')) x(id,key) on x.id=b.id;
create function public.has_team_permission(p_team uuid,p_permission text) returns boolean language sql stable as $$
 select p_permission='devices.view' and p_team::text=current_setting('ci.allowed_team',true)
$$;
\ir p2_9_5_3_4_attempt_journal_candidate.sql
-- Historical component service is still set to August by the preceding test.
do $$
declare t timestamptz:='2026-06-14 16:00:00+00'; h text:=repeat('1',64); r jsonb; n bigint; old_hours numeric;
begin
 select count(*) into n from public.connected_sessions;
 select hours into old_hours from public.cars where id='00000000-0000-0000-0000-000000000101';
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'historical_hours_review' then raise exception 'Expected historical rejection: %',r; end if;
 if (select count(*) from public.connected_sessions)<>n or (select hours from public.cars where id='00000000-0000-0000-0000-000000000101') is distinct from old_hours then raise exception 'Rejected attempt changed official records';end if;
 if not exists(select 1 from public.connected_bridge_import_attempts where outcome='review' and session_id is null and batch_id is null) then raise exception 'Missing durable rejection';end if;
 update public.components set last_maintenance_date='2026-05-23' where id='00000000-0000-0000-0000-000000000301';
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'false' then raise exception 'Import failed: %',r;end if;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-B-key',public.ci_identity(t,repeat('2',64)),'aim-xrk:'||h,public.ci_payload(t,repeat('2',64),h));
 if r->>'duplicate' is distinct from 'true' then raise exception 'Duplicate failed: %',r;end if;
 if (select count(*) from public.connected_sessions)<>n+1 then raise exception 'Wrong session count';end if;
 if (select count(distinct session_id) from public.connected_bridge_import_attempts where outcome in ('imported','duplicate'))<>1 then raise exception 'Wrong session linkage';end if;
 r:=public.ingest_connected_session_from_bridge('fixture-team2-bridge-A-key',public.ci_identity(t,h)||jsonb_build_object('team_id','00000000-0000-0000-0000-000000000001'),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'false' then raise exception 'Cross-team identity incorrectly deduplicated';end if;
 if (select count(*) from public.connected_bridge_import_attempts where team_id='00000000-0000-0000-0000-000000000002')<>1 then raise exception 'Credential team not respected';end if;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||repeat('3',64),public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'canonical_invalid' then raise exception 'Expected canonical rejection';end if;
 begin
  perform public.ingest_connected_session_from_bridge('fixture-invalid-bridge-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
  raise exception 'Invalid key accepted';
 exception when raise_exception then
  if sqlerrm not like 'Credenziale bridge non valida%' then raise;end if;
 end;
 if (select count(*) from public.connected_bridge_import_attempts)<>5 then raise exception 'Unexpected journal count';end if;
 if has_function_privilege('anon','public.ingest_connected_session_bridge_core(text,jsonb,text,jsonb)','execute') or has_function_privilege('authenticated','public.ingest_connected_session_bridge_core(text,jsonb,text,jsonb)','execute') then raise exception 'Core exposed';end if;
 if has_table_privilege('anon','public.connected_bridge_import_attempts','select') or has_table_privilege('authenticated','public.connected_bridge_import_attempts','insert') or has_table_privilege('authenticated','public.connected_bridge_import_attempts','update') or has_table_privilege('authenticated','public.connected_bridge_import_attempts','delete') then raise exception 'Journal permissions too broad';end if;
end $$;
set role authenticated;
select set_config('ci.allowed_team','00000000-0000-0000-0000-000000000001',false);
do $$ begin
 if (select count(*) from public.connected_bridge_import_attempts)<>4 then raise exception 'RLS team1 mismatch';end if;
 if exists(select 1 from public.connected_bridge_import_attempts where team_id='00000000-0000-0000-0000-000000000002') then raise exception 'RLS cross-team leak';end if;
end $$;
select set_config('ci.allowed_team','',false);
do $$ begin if exists(select 1 from public.connected_bridge_import_attempts) then raise exception 'RLS no-permission leak';end if;end $$;
reset role;
select 'PASS durable attempt journal, rollback, duplicate, team isolation, permissions' as result;
