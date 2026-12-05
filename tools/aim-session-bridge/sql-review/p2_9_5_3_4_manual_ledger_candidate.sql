-- REVIEW ONLY. Append-only evidence for future manual accounting.
-- Not a backfill: legacy turns have no provable original attribution.
create table public.manual_turn_hour_movements (
 id uuid primary key default gen_random_uuid(),
 team_id uuid not null,
 turn_id uuid not null,
 car_id uuid not null,
 actor_user_id uuid,
 operation_id uuid not null,
 target_kind text not null check(target_kind in ('car','component','mount')),
 target_id uuid not null,
 counter_name text not null,
 before_value numeric,
 after_value numeric not null,
 recorded_at timestamptz not null default clock_timestamp(),
 unique(operation_id,target_kind,target_id,counter_name),
 check((target_kind='car' and counter_name in ('hours','total_hours')) or
 (target_kind='component' and counter_name in ('hours','life_hours','work_hours')) or
 (target_kind='mount' and counter_name='hours_used')),
 check(after_value>=0),
 check(target_kind<>'car' or target_id=car_id)
);
create index manual_turn_hour_movements_turn on public.manual_turn_hour_movements(team_id,turn_id,recorded_at);
alter table public.manual_turn_hour_movements enable row level security;
revoke all on public.manual_turn_hour_movements from public,anon,authenticated;
grant select on public.manual_turn_hour_movements to authenticated;
create policy manual_turn_hour_movements_read on public.manual_turn_hour_movements
 for select to authenticated using(public.has_team_permission(team_id,'devices.view'));
-- No client write grant, no automatic reversal, no fabricated historical rows.
-- The accounting trigger must record actual before/after counters atomically
-- before this ledger can serve as evidence for a correction.
