-- REVIEW ONLY. Operator intent is not permission to change counters yet.
-- Bind the decision to one immutable server attempt and one original operation.
create table public.manual_aim_reconciliation_intents (
 id uuid primary key default gen_random_uuid(),
 team_id uuid not null,
 attempt_id uuid not null references public.connected_bridge_import_attempts(id),
 turn_id uuid not null,
 original_operation_id uuid not null,
 car_id uuid not null,
 actor_user_id uuid not null,
 reason text not null check(length(trim(reason)) between 1 and 500),
 created_at timestamptz not null default clock_timestamp()
);
alter table public.manual_aim_reconciliation_intents enable row level security;
revoke all on public.manual_aim_reconciliation_intents from public,anon,authenticated;
grant select on public.manual_aim_reconciliation_intents to authenticated;
create policy manual_aim_intent_read on public.manual_aim_reconciliation_intents for select to authenticated
 using(public.has_team_permission(team_id,'devices.view') and public.has_team_permission(team_id,'events.view'));
-- Internal validation helper; no exposed write RPC until real operator permission
-- and atomic Bridge consumption are verified. No changes to counters or turns.
create function public.validate_manual_aim_intent(p_attempt uuid,p_turn uuid,p_reason text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,public
as $$
declare
 j public.connected_bridge_import_attempts%rowtype;
 t public.event_car_turns%rowtype;
 v_car uuid; v_op uuid; v_count integer; v_candidate jsonb;
begin
 if auth.uid() is null or coalesce(length(trim(p_reason)),0) not between 1 and 500 then
  raise exception 'Reconciliation review: identità o motivazione mancante';end if;
 select * into j from public.connected_bridge_import_attempts where id=p_attempt;
 if not found or j.reason_code<>'manual_turn_review' or j.outcome<>'review'
  or j.review_snapshot->>'schema' is distinct from 'manual_review_snapshot_v1'
  or j.review_snapshot->'candidate_limit_exceeded' is distinct from 'false'::jsonb
  or jsonb_typeof(j.review_snapshot->'candidates') is distinct from 'array'
 then raise exception 'Reconciliation review: tentativo non valido';end if;
 perform pg_advisory_xact_lock(hashtextextended('mm-aim-ingest:'||j.team_id::text,0));
 if jsonb_array_length(j.review_snapshot->'candidates')<>1 then
  raise exception 'Reconciliation review: più turni compatibili';end if;
 v_candidate:=j.review_snapshot->'candidates'->0;
 if v_candidate->>'turn_id' is distinct from p_turn::text then
  raise exception 'Reconciliation review: turno non corrispondente';end if;
 select * into t from public.event_car_turns where id=p_turn and team_id=j.team_id;
 if not found or t.connected_session_id is not null or coalesce(t.hours_source,'turn')='connected'
  or t.minutes is null or t.minutes<=0
  or t.minutes::numeric is distinct from (v_candidate->>'manual_minutes')::numeric
  or t.recorded_at is distinct from (v_candidate->>'recorded_at')::timestamptz
 then raise exception 'Reconciliation review: turno modificato o non valido';end if;
 select ec.car_id into v_car from public.event_cars ec join public.events e on e.id=ec.event_id and e.team_id=ec.team_id where ec.id=t.event_car_id and ec.team_id=j.team_id and e.id::text=v_candidate->>'event_id';
 if v_car is null or v_car::text is distinct from j.review_snapshot->>'car_id' then
  raise exception 'Reconciliation review: vettura non corrispondente';end if;
 select count(distinct m.operation_id) into v_count from public.manual_turn_hour_movements m
 where m.team_id=j.team_id and m.turn_id=t.id and m.car_id=v_car
 and not exists(select 1 from public.manual_turn_hour_reversals r where r.original_operation_id=m.operation_id or r.reversal_operation_id=m.operation_id);
 if v_count<>1 then raise exception 'Reconciliation review: attribuzione originale non univoca';end if;
 select m.operation_id into v_op from public.manual_turn_hour_movements m
 where m.team_id=j.team_id and m.turn_id=t.id and m.car_id=v_car
 and not exists(select 1 from public.manual_turn_hour_reversals r where r.original_operation_id=m.operation_id or r.reversal_operation_id=m.operation_id)
 limit 1;
 -- A snapshot taken before the current accounting operation is stale even
 -- if the operator later restores the original duration and timestamp.
 if exists(select 1 from public.manual_turn_hour_movements m
  where m.team_id=j.team_id and m.turn_id=t.id and m.operation_id=v_op
   and m.recorded_at>j.recorded_at)
 then raise exception 'Reconciliation review: tentativo precedente alla modifica del turno';end if;
 return jsonb_build_object('team_id',j.team_id,'attempt_id',j.id,'turn_id',t.id,'car_id',v_car,
 'original_operation_id',v_op,'actor_user_id',auth.uid(),'reason',trim(p_reason),'can_apply',false);
end;
$$;
revoke all on function public.validate_manual_aim_intent(uuid,uuid,text) from public,anon,authenticated,service_role;

-- Authorization records intent only; no import, deletion or hours update.
create function public.authorize_manual_aim_reconciliation(p_attempt uuid,p_turn uuid,p_reason text)
returns uuid language plpgsql security definer set search_path=pg_catalog,public
as $$
declare v_team uuid; v jsonb; v_id uuid;
begin
 select team_id into v_team from public.connected_bridge_import_attempts where id=p_attempt;
 if v_team is null or auth.uid() is null
 or not coalesce(public.has_team_permission(v_team,'devices.edit'),false)
 or not coalesce(public.has_team_permission(v_team,'events.edit'),false)
 then raise exception 'Reconciliation review: autorizzazione negata' using errcode='42501';end if;
 v:=public.validate_manual_aim_intent(p_attempt,p_turn,p_reason);
 if (v->>'team_id')::uuid is distinct from v_team then raise exception 'Reconciliation review: team non corrispondente';end if;
 -- Do not authorize an old attempt for a session already imported, or create
 -- overlapping valid approvals for the same manual operation. Team lock held.
 if exists(select 1 from public.connected_bridge_import_attempts j
   join public.connected_bridge_import_attempts done on done.team_id=j.team_id
     and done.external_batch_id=j.external_batch_id and done.outcome in ('imported','duplicate')
   where j.id=p_attempt and j.team_id=v_team)
 then raise exception 'Reconciliation review: sessione già importata';end if;
 if exists(select 1 from public.manual_aim_reconciliation_intents i
   where i.team_id=v_team and i.original_operation_id=(v->>'original_operation_id')::uuid
   and i.created_at>clock_timestamp()-interval '24 hours')
 then raise exception 'Reconciliation review: autorizzazione già presente';end if;
 insert into public.manual_aim_reconciliation_intents(team_id,attempt_id,turn_id,original_operation_id,car_id,actor_user_id,reason)
 values(v_team,p_attempt,p_turn,(v->>'original_operation_id')::uuid,(v->>'car_id')::uuid,auth.uid(),trim(p_reason))
 returning id into v_id;
 return v_id;
end;
$$;
revoke all on function public.authorize_manual_aim_reconciliation(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.authorize_manual_aim_reconciliation(uuid,uuid,text) to authenticated;

-- Applied receipt preserves original turn including notes, driver and fuel.
-- The private consumer must write it in the same transaction as the official
-- session, reversal, and turn conversion. No direct client mutations.
create table public.manual_aim_reconciliation_receipts(
 intent_id uuid primary key references public.manual_aim_reconciliation_intents(id),
 team_id uuid not null,
 turn_id uuid not null unique,
 session_id uuid not null unique references public.connected_sessions(id),
 reversal_operation_id uuid not null unique references public.manual_turn_hour_reversals(reversal_operation_id),
 original_turn jsonb not null check(jsonb_typeof(original_turn)='object'),
 applied_at timestamptz not null default clock_timestamp()
);
alter table public.manual_aim_reconciliation_receipts enable row level security;
revoke all on public.manual_aim_reconciliation_receipts from public,anon,authenticated;
grant select on public.manual_aim_reconciliation_receipts to authenticated;
create policy manual_aim_receipt_read on public.manual_aim_reconciliation_receipts for select to authenticated
 using(public.has_team_permission(team_id,'devices.view') and public.has_team_permission(team_id,'events.view'));

-- Re-evaluate the approving actor, without forging auth.uid() or JWT claims.
-- Mirrors the current production has_team_permission implementation.
create function public.manual_aim_actor_permission(p_team uuid,p_actor uuid,p_permission text)
returns boolean language sql stable security invoker set search_path=pg_catalog,public
as $$
 select coalesce((select case when tu.role='owner' then true
  else coalesce((select tup.is_allowed from public.team_user_permissions tup
   where tup.team_user_id=tu.id and tup.permission_code=p_permission),
   exists(select 1 from public.role_permissions rp where rp.role=tu.role and rp.permission_code=p_permission)) end
  from public.team_users tu where tu.team_id=p_team and tu.auth_user_id=p_actor
   and coalesce(tu.is_active,true)
   and exists(select 1 from public.app_permissions ap where ap.code=p_permission)
  order by tu.created_at asc limit 1),false)
$$;
revoke all on function public.manual_aim_actor_permission(uuid,uuid,text) from public,anon,authenticated,service_role;

-- Resolve only a previously authorized exact attempt. Caller MUST hold team lock.
-- This is read-only and does not permit skipping the manual guard yet.
create function public.find_manual_aim_approved_intent(
 p_team uuid,p_car uuid,p_bridge uuid,p_hash text,p_batch text,p_started timestamptz,
 p_candidates jsonb,p_engine numeric,p_track numeric,p_laps integer)
returns uuid language plpgsql security invoker set search_path=pg_catalog,public
as $$
declare v_id uuid; v_n integer;
begin
 if jsonb_typeof(p_candidates) is distinct from 'array' then return null;end if;
 if jsonb_array_length(p_candidates)<>1 then return null;end if;
 select count(*),min(i.id::text)::uuid into v_n,v_id
 from public.manual_aim_reconciliation_intents i
 join public.connected_bridge_import_attempts j on j.id=i.attempt_id and j.team_id=i.team_id
 where i.team_id=p_team and i.car_id=p_car and j.bridge_id=p_bridge
 and j.source_sha256=p_hash and j.external_batch_id=p_batch and j.session_started_at=p_started
 and j.outcome='review' and j.reason_code='manual_turn_review'
 and j.review_snapshot->'candidates'=p_candidates
 and (j.review_snapshot->>'engine_seconds')::numeric=p_engine
 and (j.review_snapshot->>'track_seconds')::numeric=p_track
 and (j.review_snapshot->>'laps_count')::integer=p_laps
 and i.turn_id::text=p_candidates->0->>'turn_id'
 and i.created_at>clock_timestamp()-interval '24 hours'
 and not exists(select 1 from public.manual_aim_reconciliation_receipts r where r.intent_id=i.id)
 and public.manual_aim_actor_permission(i.team_id,i.actor_user_id,'devices.edit')
 and public.manual_aim_actor_permission(i.team_id,i.actor_user_id,'events.edit')
 and exists(select 1 from public.manual_turn_hour_movements m where m.team_id=i.team_id
  and m.turn_id=i.turn_id and m.car_id=i.car_id and m.operation_id=i.original_operation_id)
 and not exists(select 1 from public.manual_turn_hour_reversals r where r.original_operation_id=i.original_operation_id);
 if v_n<>1 then return null;end if;
 return v_id;
end;
$$;
revoke all on function public.find_manual_aim_approved_intent(uuid,uuid,uuid,text,text,timestamptz,jsonb,numeric,numeric,integer) from public,anon,authenticated,service_role;
