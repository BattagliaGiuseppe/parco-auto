\set ON_ERROR_STOP on
-- Run only against the disposable CI schema. Real PostgreSQL roles/RLS,
-- simulated actor claims; actual Supabase JWT verification remains a staging gate.
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
insert into public.events(id,team_id,date,end_date) values
 ('00000000-0000-0000-0000-000000000861','00000000-0000-0000-0000-000000000001','2026-06-23','2026-06-23');
insert into public.event_cars values
 ('00000000-0000-0000-0000-000000000862','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000861','00000000-0000-0000-0000-000000000101');
insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at)
 values('00000000-0000-0000-0000-000000000863','00000000-0000-0000-0000-000000000001',
 '00000000-0000-0000-0000-000000000862','turn',30,'2026-06-23 10:00:00+00');
do $$
declare h text:=encode(extensions.digest('ci-reconciliation-rls-2026-06-23','sha256'),'hex'); t timestamptz:='2026-06-23 10:00:00+00';r jsonb;
begin
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Missing review for role test: %',r;end if;
end $$;
select set_config('ci.rls_attempt',(select id::text from public.connected_bridge_import_attempts where session_started_at='2026-06-23 10:00:00+00' and reason_code='manual_turn_review' limit 1),false);
-- Role identities used below: team1 owner, team2 owner, team1 read-only.
insert into public.team_users(id,team_id,auth_user_id,role,is_active) values
 ('00000000-0000-0000-0000-000000000864','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000865','ci_read_only',true);
insert into public.role_permissions values('ci_read_only','devices.view'),('ci_read_only','events.view');
set role authenticated;
do $$
declare a uuid:=current_setting('ci.rls_attempt')::uuid;tr uuid:='00000000-0000-0000-0000-000000000863';i uuid;
begin
 i:=public.authorize_manual_aim_reconciliation(a,tr,'authorized via authenticated role');
 if not exists(select 1 from public.manual_aim_reconciliation_intents where id=i and attempt_id=a) then raise exception 'Owner cannot see approval';end if;
 if not exists(select 1 from public.manual_aim_reconciliation_receipts where team_id='00000000-0000-0000-0000-000000000001') then raise exception 'Owner cannot see prior receipt';end if;
 begin
  update public.manual_aim_reconciliation_intents set reason='forged' where id=i;
  raise exception 'Client can mutate approval';
 exception when insufficient_privilege then null;
 end;
 begin
  delete from public.manual_aim_reconciliation_receipts where team_id='00000000-0000-0000-0000-000000000001';
  raise exception 'Client can delete receipt';
 exception when insufficient_privilege then null;
 end;
end $$;
select set_config('ci.actor','00000000-0000-0000-0000-000000000799',false);
do $$
begin
 if exists(select 1 from public.manual_aim_reconciliation_intents) or exists(select 1 from public.manual_aim_reconciliation_receipts) then raise exception 'Cross-team approval or receipt leak';end if;
 begin
  perform public.authorize_manual_aim_reconciliation(current_setting('ci.rls_attempt')::uuid,'00000000-0000-0000-0000-000000000863','wrong tenant');
  raise exception 'Foreign team authorization accepted';
 exception when insufficient_privilege then null;
 end;
end $$;
select set_config('ci.actor','00000000-0000-0000-0000-000000000865',false);
do $$
begin
 if not exists(select 1 from public.manual_aim_reconciliation_intents where attempt_id=current_setting('ci.rls_attempt')::uuid) or not exists(select 1 from public.manual_aim_reconciliation_receipts) then raise exception 'Reader cannot see permitted records';end if;
 begin
  perform public.authorize_manual_aim_reconciliation(current_setting('ci.rls_attempt')::uuid,'00000000-0000-0000-0000-000000000863','reader');
  raise exception 'Read-only approval accepted';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;
set role anon;
do $$
begin
 begin
  perform public.authorize_manual_aim_reconciliation(current_setting('ci.rls_attempt')::uuid,'00000000-0000-0000-0000-000000000863','anonymous');
  raise exception 'Anonymous authorization accepted';
 exception when insufficient_privilege then null;
 end;
 begin
  perform 1 from public.manual_aim_reconciliation_intents;
  raise exception 'Anonymous can read approvals';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;
select 'PASS authenticated/anon roles, owner approval, reader-only access and cross-tenant RLS' as result;
