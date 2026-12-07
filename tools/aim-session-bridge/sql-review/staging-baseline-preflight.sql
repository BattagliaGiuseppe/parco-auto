-- P2.9.5.3.4 read-only baseline preflight. Run BEFORE applying any candidate.
-- Returns one row per required object; 'missing' or 'unexpected' blocks staging.
with required_columns(table_name,columns) as (
 values
 ('connected_bridge_keys',array['id','team_id','bridge_id','key_hash','revoked_at','expires_at','created_at']),
 ('connected_bridges',array['id','team_id','status']),
 ('connected_devices',array['id','team_id','car_id','status','session_authority','acquisition_mode','default_driver_id','routing_mode','serial_number','external_device_id','last_seen_at','hybrid_fallback_activated_at']),
 ('cars',array['id','team_id','hours','total_hours']),
 ('components',array['id','team_id','car_id','is_active','hours','life_hours','work_hours','last_maintenance_date']),
 ('car_components',array['id','team_id','car_id','component_id','mounted_at','installed_at','created_at','removed_at','hours_used']),
 ('events',array['id','team_id','date','end_date','circuit_id']),
 ('event_cars',array['id','team_id','event_id','car_id']),
 ('event_car_turns',array['id','team_id','event_car_id','event_session_id','minutes','laps','notes','driver_id','recorded_at','connected_session_id','hours_source']),
 ('event_sessions',array['id','team_id','event_id','name','session_type','starts_at','ends_at','notes','connected_session_id','source']),
 ('event_car_turn_metrics',array['team_id','turn_id','event_id','event_car_id','best_lap_ms','avg_lap_ms','updated_at']),
 ('connected_ingest_batches',array['id','team_id','device_id','external_batch_id','payload_hash','status','points_count','raw_storage_path','metadata','processed_at','error_message']),
 ('connected_sessions',array['id','team_id','device_id','car_id','ingest_batch_id','started_at','ended_at','status','source','metadata','engine_seconds','track_seconds','laps_count','activity_type','track_name','best_lap_seconds','detected_circuit_id','track_entry_at','track_exit_at','event_id','event_car_id','event_session_id','event_car_turn_id','reconciliation_status','reconciliation_message','reconciled_at','day_group_key']),
 ('connected_session_laps',array['team_id','connected_session_id','lap_number','lap_time_seconds']),
 ('connected_hour_ledger',array['team_id','connected_session_id','car_id','hours_delta','metadata','reversed_at']),
 ('app_permissions',array['code']),
 ('team_users',array['id','team_id','auth_user_id','role','is_active','created_at']),
 ('team_user_permissions',array['team_user_id','permission_code','is_allowed']),
 ('role_permissions',array['role','permission_code']),
 ('connected_routing_observations',array['id','team_id','status','bridge_id','resolved_device_id','identity','session_started_at']),
 ('connected_vehicle_aliases',array['id','team_id','provider','alias_type','alias_normalized','car_id','valid_from','valid_to']),
 ('connected_device_car_assignments',array['id','team_id','device_id','car_id','valid_from','valid_to']),
 ('connected_bridge_devices',array['team_id','bridge_id','device_id','enabled'])
), column_results as (
 select 'columns' as category,e.table_name as object_name,
 case when count(c.column_name)=cardinality(e.columns) then 'ok' else 'missing' end as status,
 coalesce(string_agg(x.column_name,', ' order by x.column_name) filter(where c.column_name is null),'') as details
 from required_columns e cross join lateral unnest(e.columns) x(column_name)
 left join information_schema.columns c on c.table_schema='public' and c.table_name=e.table_name and c.column_name=x.column_name
 group by e.table_name,e.columns
), required_rpc(signature,private) as (
 values ('public.ingest_connected_session_from_bridge(text,jsonb,text,jsonb)',false),
 ('public.ingest_connected_session_routed_internal(uuid,uuid,text,jsonb)',true),
 ('public.resolve_connected_bridge_route(text,jsonb)',false),
 ('public.apply_connected_session_hours(uuid)',true),
 ('public.apply_turn_hours_delta(uuid,timestamptz,numeric)',true),
 ('public.reconcile_connected_session(uuid,boolean)',true),
 ('public.trg_sync_turn_hours_to_assets()',true),
 ('public.has_team_permission(uuid,text)',false),
 ('public.apply_connected_routing_mapping(uuid,uuid,uuid,uuid,boolean)',false)
), rpc_results as (
 select 'rpc' as category,signature as object_name,
 case when to_regprocedure(signature) is null then 'missing'
 when private and (has_function_privilege('anon',to_regprocedure(signature),'execute') or has_function_privilege('authenticated',to_regprocedure(signature),'execute')) then 'unexpected'
 else 'ok' end as status,''::text as details from required_rpc
), required_triggers(table_name,trigger_name) as (
 values ('event_car_turns','trg_sync_turn_hours_to_assets'),('event_car_turns','trg_connected_default_driver'),
 ('connected_sessions','trg_guard_hybrid_session_overlap')
), trigger_results as (
 select 'trigger' as category,table_name||'.'||trigger_name as object_name,
 case when exists(select 1 from pg_trigger t where t.tgrelid=to_regclass('public.'||r.table_name) and t.tgname=r.trigger_name and t.tgenabled in ('O','A') and not t.tgisinternal) then 'ok' else 'missing' end as status,
 ''::text as details from required_triggers r
), required_indexes(table_name,index_name) as (
 values ('event_car_turns','event_car_turns_connected_session_uidx'),
 ('connected_sessions','connected_sessions_ingest_batch_id_key'),
 ('connected_hour_ledger','connected_hour_ledger_connected_session_id_key')
), index_results as (
 select 'index' as category,table_name||'.'||index_name as object_name,
 case when exists(select 1 from pg_index i join pg_class c on c.oid=i.indexrelid where i.indrelid=to_regclass('public.'||r.table_name) and c.relname=r.index_name and i.indisunique and i.indisvalid and i.indisready) then 'ok' else 'missing' end as status,
 ''::text as details from required_indexes r
), baseline_objects(object_name) as (
 values ('connected_bridge_import_attempts'),('manual_turn_hour_movements'),('manual_turn_hour_reversals'),('manual_aim_reconciliation_intents'),('manual_aim_reconciliation_receipts')
), baseline_results as (
 select 'baseline' as category,object_name,case when to_regclass('public.'||object_name) is null then 'ok' else 'unexpected' end as status,'Candidate table must not already exist before install' as details from baseline_objects
)
select * from column_results union all select * from rpc_results union all select * from trigger_results union all select * from index_results union all select * from baseline_results order by category,object_name;
