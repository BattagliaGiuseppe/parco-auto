-- P2.9.5.3.4 review candidate; do not apply before integration validation.
create or replace function public.ingest_connected_session_from_bridge(
  p_bridge_key text,
  p_identity jsonb,
  p_external_batch_id text,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public','extensions'
as $function$
declare
  v_route jsonb;
  v_status text;
  v_reason text;
  v_device_id uuid;
  v_car_id uuid;
  v_team_id uuid;
  d public.connected_devices%rowtype;
  v_payload jsonb;
  v_laps jsonb;
  v_lap jsonb;
  v_started_at timestamptz;
  v_identity_started_at timestamptz;
  v_ended_at timestamptz;
  v_lap_number integer;
  v_lap_time numeric;
  v_best_lap numeric;
  v_max_lap_speed numeric;
  v_engine_seconds numeric;
  v_track_seconds numeric;
  v_laps_count integer;
  v_seen_laps integer[] := array[]::integer[];
  v_result jsonb;
  v_date_validation jsonb;
  v_policy jsonb;
  v_existing_batch public.connected_ingest_batches%rowtype;
  v_existing_session public.connected_sessions%rowtype;
  v_canonical_hash text;
  v_source_hash text;
  v_logger_serial text;
  v_matches integer;
  v_manual_candidates jsonb;
begin
  if coalesce(char_length(p_bridge_key),0)<20 then raise exception 'Bridge Key non valida'; end if;
  if coalesce(trim(p_external_batch_id),'')='' or char_length(p_external_batch_id)>200 then raise exception 'external_batch_id non valido'; end if;
  if p_payload is null or jsonb_typeof(p_payload)<>'object' then raise exception 'Payload ufficiale non valido'; end if;
  if p_identity is null or jsonb_typeof(p_identity)<>'object' then raise exception 'Identità routing non valida'; end if;

  v_route:=public.resolve_connected_bridge_route(p_bridge_key,p_identity);
  v_status:=v_route->>'status';
  v_reason:=v_route->>'reason_code';
  if v_status<>'resolved' or coalesce((v_route->>'safe_to_ingest')::boolean,false)<>true then
    raise exception 'Routing bridge non risolto: status=% reason=%',coalesce(v_status,'unknown'),coalesce(v_reason,'unknown');
  end if;

  begin
    v_device_id:=(v_route->>'resolved_device_id')::uuid;
    v_car_id:=(v_route->>'resolved_car_id')::uuid;
    v_team_id:=(v_route->>'team_id')::uuid;
  exception when others then
    raise exception 'Resolver bridge ha restituito identificativi non validi';
  end;
  if v_device_id is null or v_car_id is null or v_team_id is null then
    raise exception 'Resolver bridge incompleto';
  end if;

  select * into d
    from public.connected_devices
   where id=v_device_id and team_id=v_team_id and status='active';
  if not found then raise exception 'Dispositivo risolto non attivo'; end if;
  if d.session_authority<>'external_logger' then
    raise exception 'Ingest logger esterno rifiutato: autorità sessione = %',d.session_authority;
  end if;
  if d.acquisition_mode not in ('external_logger','hybrid') then
    raise exception 'Ingest logger esterno non consentito in modalità %',d.acquisition_mode;
  end if;
  if not exists(select 1 from public.cars where id=v_car_id and team_id=v_team_id) then
    raise exception 'Vettura risolta non valida';
  end if;


  begin
    v_started_at:=nullif(p_payload->>'started_at','')::timestamptz;
    v_ended_at:=nullif(p_payload->>'ended_at','')::timestamptz;
    v_identity_started_at:=nullif(p_identity->>'session_started_at','')::timestamptz;
  exception when others then raise exception 'started_at/ended_at/identity timestamp non validi'; end;
  if v_started_at is null then raise exception 'started_at obbligatorio'; end if;
  if v_ended_at is null then raise exception 'ended_at obbligatorio per una sessione ufficiale'; end if;
  if v_identity_started_at is null or abs(extract(epoch from(v_started_at-v_identity_started_at)))>2 then
    raise exception 'identity.session_started_at non coincide con payload.started_at';
  end if;
  if v_ended_at<v_started_at or v_ended_at>v_started_at+interval '48 hours' then
    raise exception 'Durata sessione non valida';
  end if;
  if v_started_at>now()+interval '5 minutes' or v_ended_at>now()+interval '5 minutes' then
    raise exception 'Timestamp sessione nel futuro non valido';
  end if;

  v_date_validation:=coalesce(p_payload#>'{metadata,date_validation}','{}'::jsonb);
  if coalesce((v_date_validation->>'official_ingest_ready')::boolean,false)<>true
     or coalesce(v_date_validation->>'status','')<>'validated' then
    raise exception 'Metadata data AiM non validato per Official Ingest';
  end if;

  v_policy:=coalesce(p_payload#>'{metadata,production_import_policy}','{}'::jsonb);
  if coalesce(v_policy->>'status','')<>'ready'
     or coalesce((v_policy->>'automatic_official_ingest')::boolean,false)<>true
     or coalesce(v_policy->>'id','')<>'aim_track_session_strict_v1' then
    raise exception 'Production Import Policy non pronta per Official Ingest';
  end if;

  v_laps:=coalesce(p_payload->'laps','[]'::jsonb);
  if jsonb_typeof(v_laps)<>'array' then raise exception 'laps deve essere un array'; end if;
  if jsonb_array_length(v_laps)>500 then raise exception 'Troppi giri nel payload'; end if;

  for v_lap in select value from jsonb_array_elements(v_laps) loop
    begin
      v_lap_number:=nullif(v_lap->>'lap_number','')::integer;
      v_lap_time:=nullif(v_lap->>'lap_time_seconds','')::numeric;
    exception when others then raise exception 'Dati giro non validi'; end;
    if v_lap_number is null or v_lap_number<=0 then raise exception 'lap_number non valido'; end if;
    if v_lap_number=any(v_seen_laps) then raise exception 'lap_number duplicato: %',v_lap_number; end if;
    v_seen_laps:=array_append(v_seen_laps,v_lap_number);
    if v_lap_time is not null and (v_lap_time<=0 or v_lap_time>3600) then
      raise exception 'lap_time_seconds non valido al giro %',v_lap_number;
    end if;
    if v_lap_time is not null then
      v_best_lap:=case when v_best_lap is null then v_lap_time else least(v_best_lap,v_lap_time) end;
    end if;
    begin
      if nullif(v_lap->>'max_speed','') is not null then
        if (v_lap->>'max_speed')::numeric<0 or (v_lap->>'max_speed')::numeric>600 then
          raise exception 'max_speed non valida al giro %',v_lap_number;
        end if;
        v_max_lap_speed:=greatest(coalesce(v_max_lap_speed,0),(v_lap->>'max_speed')::numeric);
      end if;
    exception when invalid_text_representation then
      raise exception 'max_speed non valida al giro %',v_lap_number;
    end;
  end loop;

  begin
    v_engine_seconds:=greatest(coalesce(nullif(p_payload->>'engine_seconds','')::numeric,0),0);
    v_track_seconds:=greatest(coalesce(nullif(p_payload->>'track_seconds','')::numeric,0),0);
    v_laps_count:=coalesce(nullif(p_payload->>'laps_count','')::integer,jsonb_array_length(v_laps));
  exception when others then raise exception 'Riepilogo durata/giri non valido'; end;
  if v_engine_seconds>172800 or v_track_seconds>172800 then raise exception 'Durata sessione oltre il limite di 48 ore'; end if;
  if v_laps_count<0 or v_laps_count>500 then raise exception 'laps_count non valido'; end if;
  if v_laps_count<jsonb_array_length(v_laps) then raise exception 'laps_count inferiore ai giri dettagliati ricevuti'; end if;
  if v_engine_seconds=0 and v_track_seconds=0 and v_laps_count=0 then raise exception 'Sessione ufficiale priva di attività'; end if;

  if nullif(p_payload->>'best_lap_seconds','') is not null then
    begin
      if (p_payload->>'best_lap_seconds')::numeric<=0 or (p_payload->>'best_lap_seconds')::numeric>3600 then
        raise exception 'best_lap_seconds non valido';
      end if;
    exception when invalid_text_representation then raise exception 'best_lap_seconds non valido'; end;
  end if;
  if nullif(p_payload->>'max_speed','') is not null then
    begin
      if (p_payload->>'max_speed')::numeric<0 or (p_payload->>'max_speed')::numeric>600 then raise exception 'max_speed non valida'; end if;
    exception when invalid_text_representation then raise exception 'max_speed non valida'; end;
  end if;
  if nullif(p_payload->>'max_rpm','') is not null then
    begin
      if (p_payload->>'max_rpm')::numeric<0 or (p_payload->>'max_rpm')::numeric>30000 then raise exception 'max_rpm non valido'; end if;
    exception when invalid_text_representation then raise exception 'max_rpm non valido'; end;
  end if;

  -- All bridge imports (including legacy clients) serialize within the authenticated team.
  -- Keep the lock until the transaction, including hours application, commits.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mm-aim-ingest:'||v_team_id::text,0));

  v_canonical_hash:=nullif(p_payload#>>'{metadata,canonical_xrk_sha256}','');
  v_source_hash:=nullif(p_payload#>>'{metadata,source_file_sha256}','');
  if v_canonical_hash is not null then
    if v_canonical_hash !~ '^[0-9a-f]{64}$'
       or coalesce(v_source_hash,'') !~ '^[0-9a-f]{64}$'
       or v_source_hash is distinct from p_identity->>'file_sha256'
       or p_external_batch_id is distinct from ('aim-xrk:'||v_canonical_hash) then
      raise exception 'Identità canonica AiM non valida';
    end if;
  end if;

  -- Never accept multiple matching historical batches as a successful duplicate.
  select count(*) into v_matches
    from public.connected_ingest_batches b
    left join public.connected_sessions cs on cs.ingest_batch_id=b.id and cs.team_id=b.team_id
   where b.team_id=v_team_id
     and (
       b.external_batch_id=p_external_batch_id
       or (v_source_hash ~ '^[0-9a-f]{64}$' and b.external_batch_id='aim-xrk:'||v_source_hash)
       or (v_canonical_hash is not null and cs.metadata->>'canonical_xrk_sha256'=v_canonical_hash)
       or (v_source_hash ~ '^[0-9a-f]{64}$' and cs.metadata->>'source_file_sha256'=v_source_hash)
     );
  if v_matches>1 then
    raise exception 'Routing conflict: multipli batch AiM esistenti; revisione necessaria';
  end if;
  if v_matches=1 then
    select b.* into v_existing_batch
      from public.connected_ingest_batches b
      left join public.connected_sessions cs on cs.ingest_batch_id=b.id and cs.team_id=b.team_id
     where b.team_id=v_team_id
       and (
         b.external_batch_id=p_external_batch_id
         or (v_source_hash ~ '^[0-9a-f]{64}$' and b.external_batch_id='aim-xrk:'||v_source_hash)
         or (v_canonical_hash is not null and cs.metadata->>'canonical_xrk_sha256'=v_canonical_hash)
         or (v_source_hash ~ '^[0-9a-f]{64}$' and cs.metadata->>'source_file_sha256'=v_source_hash)
       );
    select * into v_existing_session from public.connected_sessions
     where ingest_batch_id=v_existing_batch.id and team_id=v_team_id;
    if not found or v_existing_batch.status is distinct from 'processed'
       or v_existing_session.device_id is distinct from v_device_id
       or v_existing_session.car_id is distinct from v_car_id
       or v_existing_session.started_at is distinct from v_started_at then
      raise exception 'Routing conflict: batch AiM esistente con stato, destinazione o inizio differente';
    end if;
    return jsonb_build_object(
      'duplicate',true,'batch_id',v_existing_batch.id,'session_id',v_existing_session.id,
      'status',v_existing_batch.status,'activity_type',v_existing_session.activity_type,
      'reconciliation_status',v_existing_session.reconciliation_status,'event_id',v_existing_session.event_id,
      'turn_id',v_existing_session.event_car_turn_id,'detected_circuit_id',v_existing_session.detected_circuit_id,
      'resolved_device_id',v_existing_session.device_id,'resolved_car_id',v_existing_session.car_id,
      'routing_status','resolved','routing_reason',v_reason,'bridge_ingest_contract_version','p2.9.5.2.4'
    );
  end if;

  -- Legacy raw-hash XRZ and uncertain matches require review, never automatic merging.
  v_logger_serial:=nullif(trim(p_identity->>'external_device_id'),'');
  if exists (
    select 1 from public.connected_sessions cs
     where cs.team_id=v_team_id and cs.metadata->>'bridge_ingest'='true'
       and cs.started_at between v_started_at-interval '2 seconds' and v_started_at+interval '2 seconds'
       and (cs.device_id=v_device_id or cs.car_id=v_car_id or
         (v_logger_serial is not null and (cs.metadata->>'logger_serial'=v_logger_serial
              or cs.metadata->>'logger_external_device_id'=v_logger_serial)))
  ) then
    raise exception 'Routing conflict: possibile sessione AiM equivalente già importata; revisione necessaria';
  end if;

  -- Conservative manual-turn guard. Snapshot only validated, team-scoped evidence.
  -- Exception DETAIL is consumed exclusively by the authenticated journal wrapper.
  select coalesce(jsonb_agg(q.item order by q.turn_id),'[]'::jsonb) into v_manual_candidates
  from (
    select t.id as turn_id,jsonb_build_object(
      'turn_id',t.id,'event_id',e.id,'car_id',ec.car_id,
      'manual_minutes',t.minutes,'recorded_at',t.recorded_at,
      'manual_hours',t.minutes/60.0,'logger_hours',v_engine_seconds/3600.0,
      'theoretical_delta_hours',(v_engine_seconds-t.minutes*60.0)/3600.0,
      'can_apply',false
    ) as item
    from public.event_car_turns t
    join public.event_cars ec on ec.id=t.event_car_id and ec.team_id=t.team_id
    join public.events e on e.id=ec.event_id and e.team_id=ec.team_id
    where t.team_id=v_team_id and ec.car_id=v_car_id
      and t.connected_session_id is null and coalesce(t.hours_source,'turn')<>'connected'
      and coalesce(t.minutes,0)>0
      and ((v_started_at at time zone 'Europe/Rome')::date between e.date and coalesce(e.end_date,e.date)
        or (t.recorded_at at time zone 'Europe/Rome')::date between (v_started_at at time zone 'Europe/Rome')::date and (v_ended_at at time zone 'Europe/Rome')::date)
    order by t.id limit 21
  ) q;
  if jsonb_array_length(v_manual_candidates)>0 then
    raise exception 'Manual turn review: possibile turno manuale già contabilizzato; verifica necessaria'
      using detail=jsonb_build_object('schema','manual_review_snapshot_v1','car_id',v_car_id,
       'engine_seconds',v_engine_seconds,'track_seconds',v_track_seconds,'laps_count',v_laps_count,
       'candidates',v_manual_candidates,'candidate_limit_exceeded',jsonb_array_length(v_manual_candidates)>20,
       'can_apply',false)::text;
  end if;

  v_payload:=p_payload||jsonb_build_object('source','external_logger','ingest_contract_version','p2.9.5.2.4');
  if nullif(v_payload->>'best_lap_seconds','') is null and v_best_lap is not null then
    v_payload:=v_payload||jsonb_build_object('best_lap_seconds',v_best_lap);
  end if;
  if nullif(v_payload->>'max_speed','') is null and v_max_lap_speed is not null then
    v_payload:=v_payload||jsonb_build_object('max_speed',v_max_lap_speed);
  end if;

  v_payload:=jsonb_set(v_payload,'{metadata}',coalesce(v_payload->'metadata','{}'::jsonb)||jsonb_build_object(
    'official_ingest',true,
    'session_authority','external_logger',
    'ingest_contract_version','p2.9.5.2.4',
    'bridge_ingest',true,
    'bridge_id',v_route->>'bridge_id',
    'routing_reason',v_reason,
    'routing_basis',coalesce(v_route->'resolution_basis','[]'::jsonb),
    'resolved_device_id',v_device_id,
    'resolved_car_id',v_car_id
  ),true);
  v_payload:=jsonb_set(v_payload,'{batch_metadata}',coalesce(v_payload->'batch_metadata','{}'::jsonb)||jsonb_build_object(
    'channel','official_session',
    'session_authority','external_logger',
    'ingest_contract_version','p2.9.5.2.4',
    'bridge_ingest',true,
    'bridge_id',v_route->>'bridge_id',
    'resolved_device_id',v_device_id,
    'resolved_car_id',v_car_id
  ),true);

  v_result:=public.ingest_connected_session_routed_internal(v_device_id,v_car_id,p_external_batch_id,v_payload);
  return v_result||jsonb_build_object(
    'channel','official_session',
    'session_authority','external_logger',
    'routing_status','resolved',
    'routing_reason',v_reason,
    'bridge_id',v_route->>'bridge_id',
    'resolved_device_id',v_device_id,
    'resolved_car_id',v_car_id,
    'bridge_ingest_contract_version','p2.9.5.2.4'
  );
end;
$function$;

revoke all on function public.ingest_connected_session_from_bridge(text,jsonb,text,jsonb) from public;
grant execute on function public.ingest_connected_session_from_bridge(text,jsonb,text,jsonb) to anon, authenticated, service_role, postgres;
