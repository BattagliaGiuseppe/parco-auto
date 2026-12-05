\set ON_ERROR_STOP on
\ir p2_9_5_3_4_hours_preview_candidate.sql
do $$
declare r jsonb;
begin
 r:=public.preview_manual_aim_hours(30,1651.617);
 if r->'can_apply' is distinct from 'false'::jsonb or abs((r->>'theoretical_delta_hours')::numeric-(1651.617-1800)/3600.0)>0.000000001 then raise exception 'Incorrect preview';end if;
 if has_function_privilege('anon','public.preview_manual_aim_hours(numeric,numeric)','execute') or has_function_privilege('authenticated','public.preview_manual_aim_hours(numeric,numeric)','execute') then raise exception 'Internal helper exposed';end if;
 begin
  perform public.preview_manual_aim_hours(-1,30);
  raise exception 'Invalid input accepted';
 exception when raise_exception then
  if sqlerrm<>'Durate non valide per anteprima' then raise;end if;
 end;
end $$;
select 'PASS theoretical preview and no mutation authorization' as result;
