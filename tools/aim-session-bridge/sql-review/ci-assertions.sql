\set ON_ERROR_STOP on
do $$
begin
 if (select count(*) from public.connected_sessions)<>1 or
    (select count(*) from public.connected_ingest_batches)<>1 or
    (select count(*) from public.connected_session_laps)<>1 or
    (select count(*) from public.ci_hours_calls)<>1 then
   raise exception 'Concurrent imports did not yield exactly one batch/session/lap/hours invocation';
 end if;
 if has_function_privilege('anon','public.ingest_connected_session_routed_internal(uuid,uuid,text,jsonb)','execute') or
    has_function_privilege('authenticated','public.ingest_connected_session_routed_internal(uuid,uuid,text,jsonb)','execute') then
   raise exception 'Internal ingest is publicly executable';
 end if;
end $$;

-- Helper checks the expected error, not merely any SQL failure.
create function public.ci_expect_block(p_key text,p_identity jsonb,p_batch text,p_payload jsonb,p_expected text)
returns void language plpgsql as $$
begin
 begin
  perform public.ingest_connected_session_from_bridge(p_key,p_identity,p_batch,p_payload);
 exception when others then
  if position(p_expected in sqlerrm)=0 then raise exception 'Expected %, got %',p_expected,sqlerrm;end if;
  return;
 end;
 raise exception 'Expected rejection: %',p_expected;
end $$;

do $$
declare t timestamptz:='2026-06-14 09:09:12+00'; t2 timestamptz:=t+interval '1 hour';
        h text:=repeat('b',64); r jsonb; p jsonb; i jsonb;
begin
 p:=public.ci_payload(t,h,h); i:=public.ci_identity(t,h);
 r:=public.ingest_connected_session_from_bridge('fixture-team2-bridge-A-key',i,'aim-xrk:'||h,p);
 if r->>'duplicate'<>'false' then raise exception 'Cross-team hash incorrectly deduplicated'; end if;
 if (select count(*) from public.connected_sessions where team_id='00000000-0000-0000-0000-000000000002')<>1 then raise exception 'Wrong team isolation'; end if;
 perform public.ci_expect_block('fixture-team1-conflict-key',i,'aim-xrk:'||h,p,'Routing conflict');
 perform public.ci_expect_block('fixture-team1-bridge-A-key',i,'aim-xrk:'||repeat('c',64),p,'Identità canonica');
 perform public.ci_expect_block('fixture-invalid-authorization-key',i,'aim-xrk:'||h,p,'Routing bridge non risolto');
 perform public.ci_expect_block('fixture-team1-bridge-A-key',i,'aim-xrk:'||h,p #- '{metadata,date_validation}','Metadata data AiM');
 perform public.ci_expect_block('fixture-team1-bridge-A-key',i,'aim-xrk:'||h,p #- '{metadata,production_import_policy}','Production Import Policy');

 -- Old XRZ has only the compressed hash: possible collision is flagged, not merged.
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-A-key',
  public.ci_identity(t2,repeat('c',64)),'aim-xrk:'||repeat('c',64),public.ci_payload(t2,repeat('c',64),null));
 if r->>'duplicate'<>'false' then raise exception 'Legacy import failed'; end if;
 perform public.ci_expect_block('fixture-team1-bridge-B-key',public.ci_identity(t2,repeat('d',64)),
 'aim-xrk:'||repeat('d',64),public.ci_payload(t2,repeat('d',64),repeat('d',64)),'possibile sessione AiM equivalente');

 -- Exact reimport of the legacy source is safe and must not apply hours again.
 r:=public.ingest_connected_session_from_bridge('fixture-team1-bridge-B-key',
  public.ci_identity(t2,repeat('c',64)),'aim-xrk:'||repeat('d',64),public.ci_payload(t2,repeat('c',64),repeat('d',64)));
 if r->>'duplicate'<>'true' then raise exception 'Legacy raw hash retry not deduplicated';end if;
 if (select count(*) from public.connected_sessions)<>3 or
    (select count(*) from public.connected_ingest_batches)<>3 or
    (select count(*) from public.ci_hours_calls)<>3 or
    (select count(*) from public.connected_session_laps)<>3 then
   raise exception 'Rejected or duplicate requests unexpectedly changed database';
 end if;
end $$;
