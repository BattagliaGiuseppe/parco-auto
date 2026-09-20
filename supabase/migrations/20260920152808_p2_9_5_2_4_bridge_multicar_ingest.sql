-- P2.9.5.2.4 - Bridge Multi-Car Official Ingest
-- Bridge Key -> server resolver -> resolved device/car -> Official Ingest.
-- The internal device/car ingest function is intentionally not executable by client roles.

create or replace function public.ingest_connected_session_routed_internal(
  p_device_id uuid,
  p_car_id uuid,
  p_external_batch_id text,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public','extensions'
as $function$
declare
  d public.connected_devices%rowtype;
  b public.connected_ingest_batches%rowtype;
  s public.connected_sessions%rowtype;
  st timestamptz;
  en timestamptz;
  laps jsonb;
  lap jsonb;
  n integer;
  h numeric;
  circuit uuid;
  rec jsonb;
  v_lat numeric;
  v_lon numeric;
  v_entry timestamptz;
  v_exit timestamptz;
  v_track_seconds numeric;
  v_engine_seconds numeric;
  v_laps_count integer;
  v_activity text;
  v_geo jsonb;
  v_track_name text;
  v_conf numeric;
begin
  if p_device_id is null or p_car_id is null then
    raise exception 'Device/vettura risolti obbligatori';
  end if;
  if coalesce(trim(p_external_batch_id),'')='' or char_length(p_external_batch_id)>200 then
    raise exception 'external_batch_id non valido';
  end if;
  if p_payload is null or jsonb_typeof(p_payload)<>'object' then
    raise exception 'Payload non valido';
  end if;

  select * into d
    from public.connected_devices
   where id=p_device_id and status='active';
  if not found then raise exception 'Dispositivo non attivo'; end if;
  if not exists(select 1 from public.cars c where c.id=p_car_id and c.team_id=d.team_id) then
    raise exception 'Vettura risolta non valida per il team';
  end if;

  select * into b
    from public.connected_ingest_batches
   where device_id=d.id and external_batch_id=p_external_batch_id;
  if found then
    select * into s from public.connected_sessions where ingest_batch_id=b.id;
    update public.connected_devices set last_seen_at=now() where id=d.id;
    return jsonb_build_object(
      'duplicate',true,'batch_id',b.id,'session_id',s.id,'status',b.status,
      'activity_type',s.activity_type,'reconciliation_status',s.reconciliation_status,
      'event_id',s.event_id,'turn_id',s.event_car_turn_id,
      'detected_circuit_id',s.detected_circuit_id,'resolved_car_id',s.car_id,
      'resolved_device_id',s.device_id
    );
  end if;

  begin st:=(p_payload->>'started_at')::timestamptz;
  exception when others then raise exception 'started_at non valido'; end;
  if st is null then raise exception 'started_at obbligatorio'; end if;
  begin en:=nullif(p_payload->>'ended_at','')::timestamptz;
  exception when others then raise exception 'ended_at non valido'; end;
  if en is not null and (en<st or en>st+interval '48 hours') then
    raise exception 'Durata sessione non valida';
  end if;

  laps:=coalesce(p_payload->'laps','[]'::jsonb);
  if jsonb_typeof(laps)<>'array' then raise exception 'laps deve essere un array'; end if;
  n:=jsonb_array_length(laps);
  if n>500 then raise exception 'Troppi giri nel payload'; end if;

  begin
    v_lat:=nullif(p_payload->>'latitude','')::numeric;
    v_lon:=nullif(p_payload->>'longitude','')::numeric;
  exception when others then raise exception 'Coordinate GPS non valide'; end;
  if (v_lat is null)<>(v_lon is null)
     or (v_lat is not null and (v_lat not between -90 and 90 or v_lon not between -180 and 180)) then
    raise exception 'Coordinate GPS non valide';
  end if;

  begin
    v_entry:=nullif(p_payload->>'track_entry_at','')::timestamptz;
    v_exit:=nullif(p_payload->>'track_exit_at','')::timestamptz;
  exception when others then raise exception 'Finestra pista non valida'; end;
  if v_entry is not null and v_exit is not null and v_exit<v_entry then
    raise exception 'track_exit_at precedente a track_entry_at';
  end if;

  begin
    v_engine_seconds:=greatest(coalesce(nullif(p_payload->>'engine_seconds','')::numeric,0),0);
    v_track_seconds:=greatest(coalesce(nullif(p_payload->>'track_seconds','')::numeric,
      case when v_entry is not null and v_exit is not null then extract(epoch from(v_exit-v_entry)) else 0 end),0);
    v_laps_count:=coalesce(nullif(p_payload->>'laps_count','')::integer,n,0);
  exception when others then
    raise exception 'Riepilogo durata/giri non valido';
  end;
  v_activity:=case
    when v_track_seconds>0 or v_laps_count>0 or v_entry is not null or v_exit is not null then 'track'
    when v_engine_seconds>0 then 'engine_only'
    else 'unknown'
  end;

  v_track_name:=nullif(p_payload->>'track_name','');
  begin v_conf:=nullif(p_payload->>'detection_confidence','')::numeric;
  exception when others then raise exception 'detection_confidence non valida'; end;

  if nullif(p_payload->>'detected_circuit_id','') is not null then
    begin circuit:=(p_payload->>'detected_circuit_id')::uuid;
    exception when others then raise exception 'detected_circuit_id non valido'; end;
    if not exists(select 1 from public.circuits where id=circuit and team_id=d.team_id) then
      raise exception 'Circuito non valido per il team';
    end if;
  elsif v_lat is not null and v_activity='track' then
    v_geo:=public.detect_connected_circuit(d.team_id,v_lat,v_lon);
    if coalesce((v_geo->>'matched')::boolean,false) then
      circuit:=(v_geo->>'circuit_id')::uuid;
      v_track_name:=coalesce(v_track_name,v_geo->>'circuit_name');
      v_conf:=greatest(coalesce(v_conf,0),coalesce((v_geo->>'confidence')::numeric,0.7));
    end if;
  end if;

  insert into public.connected_ingest_batches(
    team_id,device_id,external_batch_id,payload_hash,status,points_count,raw_storage_path,metadata
  ) values(
    d.team_id,d.id,p_external_batch_id,encode(extensions.digest(p_payload::text,'sha256'),'hex'),'received',
    greatest(coalesce(nullif(p_payload->>'points_count','')::integer,0),0),
    nullif(p_payload->>'raw_storage_path',''),coalesce(p_payload->'batch_metadata','{}'::jsonb)
  ) returning * into b;

  insert into public.connected_sessions(
    team_id,device_id,car_id,ingest_batch_id,detected_circuit_id,track_name,detection_confidence,
    started_at,ended_at,engine_on_at,engine_off_at,engine_seconds,track_seconds,laps_count,
    best_lap_seconds,max_speed,max_rpm,status,source,raw_storage_path,metadata,gps_latitude,gps_longitude,
    track_entry_at,track_exit_at,activity_type
  ) values(
    d.team_id,d.id,p_car_id,b.id,circuit,v_track_name,v_conf,
    st,en,nullif(p_payload->>'engine_on_at','')::timestamptz,nullif(p_payload->>'engine_off_at','')::timestamptz,
    v_engine_seconds,v_track_seconds,v_laps_count,nullif(p_payload->>'best_lap_seconds','')::numeric,
    nullif(p_payload->>'max_speed','')::numeric,nullif(p_payload->>'max_rpm','')::numeric,
    case when coalesce((p_payload->>'needs_review')::boolean,false) then 'needs_review' else 'processed' end,
    coalesce(nullif(p_payload->>'source',''),'device'),nullif(p_payload->>'raw_storage_path',''),
    coalesce(p_payload->'metadata','{}'::jsonb),v_lat,v_lon,v_entry,v_exit,v_activity
  ) returning * into s;

  for lap in select value from jsonb_array_elements(laps) loop
    insert into public.connected_session_laps(
      team_id,connected_session_id,lap_number,lap_time_seconds,sector_times,max_speed,started_at,ended_at,metadata
    ) values(
      d.team_id,s.id,(lap->>'lap_number')::integer,nullif(lap->>'lap_time_seconds','')::numeric,
      coalesce(lap->'sector_times','[]'::jsonb),nullif(lap->>'max_speed','')::numeric,
      nullif(lap->>'started_at','')::timestamptz,nullif(lap->>'ended_at','')::timestamptz,
      coalesce(lap->'metadata','{}'::jsonb)
    );
  end loop;

  h:=public.apply_connected_session_hours(s.id);
  begin
    rec:=public.reconcile_connected_session(s.id,true);
  exception when others then
    update public.connected_sessions
       set reconciliation_status='needs_review',reconciliation_message=left(sqlerrm,500)
     where id=s.id;
    rec:=jsonb_build_object('reconciled',false,'needs_review',true,'error',left(sqlerrm,300));
  end;

  update public.connected_ingest_batches
     set status='processed',processed_at=now(),metadata=metadata||jsonb_build_object('hours_applied',h,'reconciliation',rec)
   where id=b.id;
  update public.connected_devices set last_seen_at=now() where id=d.id;
  select * into s from public.connected_sessions where id=s.id;

  return jsonb_build_object(
    'duplicate',false,'batch_id',b.id,'session_id',s.id,'hours_applied',h,'laps_received',n,
    'activity_type',s.activity_type,'reconciliation_status',s.reconciliation_status,
    'event_id',s.event_id,'turn_id',s.event_car_turn_id,'detected_circuit_id',s.detected_circuit_id,
    'detection_confidence',s.detection_confidence,'resolved_device_id',s.device_id,'resolved_car_id',s.car_id
  );
exception when others then
  if b.id is not null then
    update public.connected_ingest_batches set status='failed',error_message=sqlerrm,processed_at=now() where id=b.id;
  end if;
  raise;
end;
$function$;

revoke all on function public.ingest_connected_session_routed_internal(uuid,uuid,text,jsonb) from public, anon, authenticated;
grant execute on function public.ingest_connected_session_routed_internal(uuid,uuid,text,jsonb) to postgres, service_role;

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
  v_existing_batch public.connected_ingest_batches%rowtype;
  v_existing_session public.connected_sessions%rowtype;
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

  -- Team-wide idempotency for bridge imports: the same XRK hash must never be routed to another logger later.
  select * into v_existing_batch
    from public.connected_ingest_batches
   where team_id=v_team_id and external_batch_id=p_external_batch_id
   order by received_at asc
   limit 1;
  if found then
    select * into v_existing_session from public.connected_sessions where ingest_batch_id=v_existing_batch.id;
    return jsonb_build_object(
      'duplicate',true,'batch_id',v_existing_batch.id,'session_id',v_existing_session.id,
      'status',v_existing_batch.status,'activity_type',v_existing_session.activity_type,
      'reconciliation_status',v_existing_session.reconciliation_status,'event_id',v_existing_session.event_id,
      'turn_id',v_existing_session.event_car_turn_id,'detected_circuit_id',v_existing_session.detected_circuit_id,
      'resolved_device_id',v_existing_session.device_id,'resolved_car_id',v_existing_session.car_id,
      'routing_status','resolved','routing_reason',v_reason,'bridge_ingest_contract_version','p2.9.5.2.4'
    );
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
