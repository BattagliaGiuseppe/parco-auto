-- F3.2 REVIEW ONLY. Pure arithmetic preview; never authorizes or applies a correction.
-- A manual turn's current duration is not proof of the original component attribution.
create or replace function public.preview_manual_aim_hours(p_manual_minutes numeric,p_engine_seconds numeric)
returns jsonb language plpgsql immutable security invoker set search_path=pg_catalog
as $$
begin
 if p_manual_minutes is null or p_engine_seconds is null
 or p_manual_minutes::text in ('NaN','Infinity','-Infinity')
 or p_engine_seconds::text in ('NaN','Infinity','-Infinity')
 or p_manual_minutes<0 or p_manual_minutes>2880
 or p_engine_seconds<0 or p_engine_seconds>172800 then
  raise exception 'Durate non valide per anteprima';
 end if;
 return jsonb_build_object(
  'manual_hours',p_manual_minutes/60.0,
  'logger_hours',p_engine_seconds/3600.0,
  'theoretical_delta_hours', (p_engine_seconds-p_manual_minutes*60)/3600.0,
  'can_apply',false,
  'reason_code','original_attribution_not_verified'
 );
end;
$$;
revoke all on function public.preview_manual_aim_hours(numeric,numeric) from public,anon,authenticated;
-- Internal helper only; no client-supplied values can authorize writes.
