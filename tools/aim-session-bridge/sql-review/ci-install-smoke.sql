\set ON_ERROR_STOP on
select set_config('ci.actor','00000000-0000-0000-0000-000000000701',false);
do $$
declare
 a uuid:='00000000-0000-0000-0000-000000000001'; car uuid:='00000000-0000-0000-0000-000000000101';
 e uuid:='00000000-0000-0000-0000-000000000901'; ec uuid:='00000000-0000-0000-0000-000000000902';
 tr uuid:='00000000-0000-0000-0000-000000000903'; motor uuid:='00000000-0000-0000-0000-000000000904';
 mount uuid:='00000000-0000-0000-0000-000000000905';t timestamptz:='2026-06-26 10:00:00+00';
 h text:=encode(extensions.digest('atomic-install-smoke','sha256'),'hex');r jsonb;j uuid;i uuid;s uuid;
begin
 insert into public.components(id,team_id,car_id,is_active,created_at,last_maintenance_date) values(motor,a,car,true,'2026-01-01','2026-01-01');
 insert into public.car_components(id,team_id,car_id,component_id,mounted_at,created_at) values(mount,a,car,motor,'2026-01-01','2026-01-01');
 insert into public.events(id,team_id,date,end_date) values(e,a,'2026-06-26','2026-06-26');
 insert into public.event_cars(id,team_id,event_id,car_id) values(ec,a,e,car);
 insert into public.event_car_turns(id,team_id,event_car_id,hours_source,minutes,recorded_at,notes)
 values(tr,a,ec,'turn',30,t,'preserve after clean install');
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'reason_code' is distinct from 'manual_turn_review' then raise exception 'Missing review after install: %',r;end if;
 select id into j from public.connected_bridge_import_attempts where source_sha256=h and review_snapshot is not null;
 i:=public.authorize_manual_aim_reconciliation(j,tr,'clean install smoke');
 perform set_config('ci.actor','',true);
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'false' or r->>'reconciliation_status' is distinct from 'reconciled' then raise exception 'Clean install reconcile failed: %',r;end if;
 s:=(r->>'session_id')::uuid;
 if not exists(select 1 from public.event_car_turns where id=tr and connected_session_id=s and minutes=5 and notes='preserve after clean install')
 or not exists(select 1 from public.manual_aim_reconciliation_receipts where intent_id=i and session_id=s)
 or abs((select hours from public.cars where id=car)-300/3600.0)>0.000000001
 or abs((select hours from public.components where id=motor)-300/3600.0)>0.000000001
 or abs((select hours_used from public.car_components where id=mount)-300/3600.0)>0.000000001 then raise exception 'Clean install accounting mismatch';end if;
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',public.ci_identity(t,h),'aim-xrk:'||h,public.ci_payload(t,h,h));
 if r->>'duplicate' is distinct from 'true' or (select count(*) from public.connected_hour_ledger where connected_session_id=s)<>1 then raise exception 'Clean install duplicate accounting';end if;
end $$;
select 'PASS manual review, approval, reversal, official hours, preserved turn and duplicate after clean install' as result;
