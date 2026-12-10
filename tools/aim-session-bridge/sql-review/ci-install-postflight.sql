\set ON_ERROR_STOP on
do $$
declare n text;
begin
 foreach n in array array['connected_bridge_import_attempts','manual_turn_hour_movements','manual_turn_hour_reversals','manual_aim_reconciliation_intents','manual_aim_reconciliation_receipts'] loop
  if not exists(select 1 from pg_class where oid=to_regclass('public.'||n) and relrowsecurity) then raise exception 'Missing RLS table: %',n;end if;
  if has_table_privilege('authenticated','public.'||n,'INSERT,UPDATE,DELETE') or has_table_privilege('anon','public.'||n,'SELECT,INSERT,UPDATE,DELETE') then raise exception 'Unsafe client grants: %',n;end if;
 end loop;
 if not has_function_privilege('anon','public.ingest_connected_session_from_bridge(text,jsonb,text,jsonb)','execute')
 or not has_function_privilege('authenticated','public.authorize_manual_aim_reconciliation(uuid,uuid,text)','execute')
 or has_function_privilege('anon','public.authorize_manual_aim_reconciliation(uuid,uuid,text)','execute')
 or has_function_privilege('authenticated','public.ingest_connected_session_bridge_core(text,jsonb,text,jsonb)','execute')
 or has_function_privilege('authenticated','public.apply_manual_aim_reconciliation(uuid,uuid)','execute')
 or not exists(select 1 from pg_trigger where tgrelid='public.event_car_turns'::regclass and tgname='trg_guard_connected_turn_client_write' and tgenabled='O')
 then raise exception 'Candidate RPC/trigger postflight failed';end if;
end $$;
select 'PASS candidate install postconditions' as result;
