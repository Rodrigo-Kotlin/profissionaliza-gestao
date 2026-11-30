-- FASE 2.8A.6.4.7 — CONTRACT SNAPSHOT
-- Local implementation only. Additive frozen academic snapshot on contracts.
-- No writer is enabled here: no backfill, no UPDATE of historical contracts,
-- no document/hash/enrollment mutation, no monetary-per-course fields.
begin;

-- -----------------------------------------------------------------------------
-- 1. Frozen academic snapshot column.
--    Existing contracts keep '[]' and remain semantically LEGACY: their source
--    of truth is still the scalar course snapshot already present in contracts.
-- -----------------------------------------------------------------------------
alter table public.contracts
  add column if not exists courses_snapshot jsonb not null default '[]'::jsonb;

-- Idempotent hardening if a previous partial run left only the column behind.
alter table public.contracts
  alter column courses_snapshot set default '[]'::jsonb,
  alter column courses_snapshot set not null;

comment on column public.contracts.courses_snapshot is
  'Frozen ordered academic snapshot (position, course_id, course_code_snapshot, course_name_snapshot, course_workload_snapshot, course_modality_snapshot). Canonical order: position, then course_id. Empty array on historical contracts means LEGACY, NEVER absence of the contracted course. No monetary data.';

-- -----------------------------------------------------------------------------
-- 2. Pure internal validator. IMMUTABLE: reads no table, catalog, clock or
--    session state. It only inspects its JSONB argument. Exhaustive key set
--    blocks unexpected structures and monetary fields from reaching readers.
--    Positions must be unique and strictly increasing; contiguity is NOT
--    required, so a gap can exist without corrupting deterministic order.
-- -----------------------------------------------------------------------------
create or replace function public._validate_contract_courses_snapshot(p_snapshot jsonb)
returns boolean
language plpgsql
immutable
set search_path = pg_catalog, public
as $$
declare
  v_element jsonb;
  v_keys text[];
  v_position numeric;
  v_prev_position numeric;
  v_course_id text;
  v_courses text[] := '{}'::text[];
begin
  if p_snapshot is null or jsonb_typeof(p_snapshot) <> 'array' then
    return false;
  end if;

  for v_element in select value from jsonb_array_elements(p_snapshot)
  loop
    if jsonb_typeof(v_element) <> 'object' then
      return false;
    end if;

    select array_agg(x.key_name order by x.key_name)
      into v_keys
      from jsonb_object_keys(v_element) as x(key_name);

    if v_keys is distinct from array[
      'course_code_snapshot',
      'course_id',
      'course_modality_snapshot',
      'course_name_snapshot',
      'course_workload_snapshot',
      'position'
    ]::text[] then
      return false;
    end if;

    if coalesce(jsonb_typeof(v_element -> 'position'), 'missing') <> 'number'
       or coalesce(jsonb_typeof(v_element -> 'course_id'), 'missing') <> 'string'
       or coalesce(jsonb_typeof(v_element -> 'course_name_snapshot'), 'missing') <> 'string'
       or coalesce(jsonb_typeof(v_element -> 'course_code_snapshot'), 'missing') not in ('string', 'null')
       or coalesce(jsonb_typeof(v_element -> 'course_workload_snapshot'), 'missing') not in ('number', 'null')
       or coalesce(jsonb_typeof(v_element -> 'course_modality_snapshot'), 'missing') not in ('string', 'null') then
      return false;
    end if;

    v_position := (v_element ->> 'position')::numeric;
    if v_position <> trunc(v_position) or v_position < 1 or v_position > 2147483647 then
      return false;
    end if;

    -- Canonical order is by position, then course_id. Position is unique, so a
    -- strictly increasing position already fixes the deterministic order.
    if v_prev_position is not null and v_position <= v_prev_position then
      return false;
    end if;
    v_prev_position := v_position;

    v_course_id := v_element ->> 'course_id';
    if v_course_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or v_course_id = any(v_courses) then
      return false;
    end if;
    v_courses := array_append(v_courses, v_course_id);

    if trim(v_element ->> 'course_name_snapshot') = '' then
      return false;
    end if;

    if jsonb_typeof(v_element -> 'course_workload_snapshot') = 'number' then
      if (v_element ->> 'course_workload_snapshot')::numeric
         <> trunc((v_element ->> 'course_workload_snapshot')::numeric)
         or (v_element ->> 'course_workload_snapshot')::numeric <= 0
         or (v_element ->> 'course_workload_snapshot')::numeric > 2147483647 then
        return false;
      end if;
    end if;

    if jsonb_typeof(v_element -> 'course_modality_snapshot') = 'string'
       and (v_element ->> 'course_modality_snapshot') not in ('PRESENCIAL', 'ONLINE', 'HIBRIDO') then
      return false;
    end if;
  end loop;

  return true;
end;
$$;

-- PostgreSQL checks EXECUTE on a CHECK-constraint function against the role
-- running INSERT/UPDATE. Browser roles cannot write public.contracts, but the
-- trusted service_role already has direct DML on that table; keeping its
-- EXECUTE avoids a regression for legitimate backend writes. The owner
-- (postgres) retains EXECUTE implicitly and is used by all SECURITY DEFINER
-- contract RPCs. No PUBLIC/anon/authenticated access is exposed.
revoke execute on function public._validate_contract_courses_snapshot(jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public._validate_contract_courses_snapshot(jsonb)
  to service_role;

alter table public.contracts
  drop constraint if exists contracts_courses_snapshot_check;

alter table public.contracts
  add constraint contracts_courses_snapshot_check
    check (
      jsonb_typeof(courses_snapshot) = 'array'
      and public._validate_contract_courses_snapshot(courses_snapshot)
    );

-- -----------------------------------------------------------------------------
-- 3. Immutability. The column is frozen from creation until a future reviewed
--    migration authorizes a trusted multi-item writer. This guard never fires
--    for legitimate DRAFT updates (contractor/notes/status), so it does not
--    break DRAFT -> PENDING_SIGNATURE -> SIGNED transitions or issue_contract.
-- -----------------------------------------------------------------------------
create or replace function public.guard_contract_courses_snapshot()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
set row_security = off
as $$
begin
  if new.courses_snapshot is distinct from old.courses_snapshot then
    raise exception 'courses_snapshot is frozen' using errcode = '55000';
  end if;
  return new;
end;
$$;

drop trigger if exists contracts_guard_courses_snapshot on public.contracts;
create trigger contracts_guard_courses_snapshot
  before update on public.contracts
  for each row execute function public.guard_contract_courses_snapshot();

revoke execute on function public.guard_contract_courses_snapshot()
  from public, anon, authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 4. Additive detail payload. The base RPC (auth, RBAC, ownership, PII masking
--    and all scalar snapshots) is intentionally untouched. Items are read via
--    the authorized list_contract_items RPC, so no JOIN multiplies rows and no
--    new ownership path is introduced. Presentation fields (courses, mode,
--    summary, divergences) are derived by the pure TypeScript read model.
-- -----------------------------------------------------------------------------
create or replace function public.get_contract_detail(p_contract_id uuid)
returns json
language plpgsql
security definer
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_result jsonb;
  v_items json;
begin
  v_result := public._get_contract_detail_base(p_contract_id)::jsonb;
  v_result := v_result || (
    select jsonb_build_object(
      'offer_code_snapshot', c.offer_code_snapshot,
      'offer_name_snapshot', c.offer_name_snapshot,
      'offer_type_snapshot', c.offer_type_snapshot,
      'price_plan_code_snapshot', c.price_plan_code_snapshot,
      'commercial_payment_method_snapshot', c.commercial_payment_method_snapshot,
      'pricing_model_snapshot', c.pricing_model_snapshot,
      'installment_count_commercial_snapshot', c.installment_count_commercial_snapshot,
      'installment_amount_snapshot', c.installment_amount_snapshot,
      'cash_price_snapshot', c.cash_price_snapshot,
      'enrollment_fee_snapshot', c.enrollment_fee_snapshot,
      'total_amount_snapshot', c.total_amount_snapshot,
      'courses_snapshot', c.courses_snapshot
    )
    from public.contracts c
    where c.id = p_contract_id
  );

  v_items := public.list_contract_items(p_contract_id);
  v_result := v_result || jsonb_build_object(
    'items', v_items,
    'item_count', json_array_length(v_items)
  );

  return coalesce((select v_result || jsonb_build_object(
    'enrollment_id', e.id,
    'enrollment_code', e.enrollment_code,
    'enrollment_status', e.status
  ) from public.enrollments e where e.contract_id = p_contract_id), v_result);
end;
$$;

revoke execute on function public.get_contract_detail(uuid) from public, anon;
grant execute on function public.get_contract_detail(uuid) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 5. Additive list payload. Same signature, same ownership, same total/page/
--    page_size semantics and exactly one row per contract. The historical
--    scalar course filter is preserved and extended with EXISTS so a contract
--    is matched by any frozen Contract Item without row duplication. Only a
--    short summary is projected; the full JSONB snapshot is never loaded here.
--    Ordering adds the primary key as a tie-breaker so paginated pages stay
--    stable when contracts share created_at.
-- -----------------------------------------------------------------------------
create or replace function public.list_contracts(
  p_search text default null,
  p_status text default null,
  p_seller_user_id uuid default null,
  p_course_id uuid default null,
  p_date_from date default null,
  p_date_to date default null,
  p_page integer default 1,
  p_page_size integer default 20
)
returns json
language plpgsql
security definer
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_has_view_all boolean;
  v_page integer;
  v_page_size integer;
  v_offset integer;
  v_total bigint;
  v_data json;
  v_seller_filter uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  if not public.has_permission('contracts.view') then
    raise exception 'Permission denied: contracts.view' using errcode = '42501';
  end if;

  v_has_view_all := public.has_permission('contracts.view_all');
  v_page := greatest(coalesce(p_page, 1), 1);
  v_page_size := least(greatest(coalesce(p_page_size, 20), 1), 100);
  v_offset := (v_page - 1) * v_page_size;

  v_seller_filter := p_seller_user_id;
  if not v_has_view_all then
    v_seller_filter := auth.uid();
  end if;

  select count(*) into v_total
  from public.contracts c
  join public.sales s on s.id = c.sale_id
  where
    (v_has_view_all or s.seller_user_id = auth.uid())
    and (p_status is null or c.status = p_status)
    and (v_seller_filter is null or s.seller_user_id = v_seller_filter)
    and (
      p_course_id is null
      or s.course_id = p_course_id
      or exists (
        select 1 from public.contract_items ci
        where ci.contract_id = c.id and ci.course_id = p_course_id
      )
    )
    and (p_date_from is null or c.created_at >= p_date_from)
    and (p_date_to is null or c.created_at <= (p_date_to + interval '1 day' - interval '1 second'))
    and (p_search is null or p_search = '' or
         c.contract_code ilike '%' || p_search || '%' or
         c.student_name_snapshot ilike '%' || p_search || '%' or
         c.contractor_name_snapshot ilike '%' || p_search || '%');

  select json_agg(row_to_json(t)) into v_data
  from (
    select
      c.id as contract_id,
      c.contract_code,
      c.status,
      c.student_id,
      st.student_code,
      c.student_name_snapshot as student_name,
      c.contractor_name_snapshot as contractor_name,
      c.course_name_snapshot as course_name,
      s.seller_user_id,
      sp.full_name as seller_name,
      c.net_value_snapshot,
      c.created_at,
      c.issued_at,
      c.signed_at,
      (select count(*) from public.contract_items ci where ci.contract_id = c.id)::integer as item_count,
      case
        when c.courses_snapshot is null or jsonb_array_length(c.courses_snapshot) = 0 then 'LEGACY'
        when jsonb_array_length(c.courses_snapshot) = 1 then 'SINGLE'
        else 'MULTIPLE'
      end as course_display_mode,
      case
        when c.courses_snapshot is null or jsonb_array_length(c.courses_snapshot) = 0
          then c.course_name_snapshot
        when jsonb_array_length(c.courses_snapshot) = 1
          then c.courses_snapshot -> 0 ->> 'course_name_snapshot'
        else jsonb_array_length(c.courses_snapshot)::text || ' cursos'
      end as course_summary
    from public.contracts c
    join public.sales s on s.id = c.sale_id
    join public.students st on st.id = c.student_id
    join public.profiles sp on sp.id = s.seller_user_id
    where
      (v_has_view_all or s.seller_user_id = auth.uid())
      and (p_status is null or c.status = p_status)
      and (v_seller_filter is null or s.seller_user_id = v_seller_filter)
      and (
        p_course_id is null
        or s.course_id = p_course_id
        or exists (
          select 1 from public.contract_items ci
          where ci.contract_id = c.id and ci.course_id = p_course_id
        )
      )
      and (p_date_from is null or c.created_at >= p_date_from)
      and (p_date_to is null or c.created_at <= (p_date_to + interval '1 day' - interval '1 second'))
      and (p_search is null or p_search = '' or
           c.contract_code ilike '%' || p_search || '%' or
           c.student_name_snapshot ilike '%' || p_search || '%' or
           c.contractor_name_snapshot ilike '%' || p_search || '%')
    order by c.created_at desc, c.id desc
    limit v_page_size
    offset v_offset
  ) t;

  return json_build_object(
    'data', coalesce(v_data, '[]'::json),
    'total', v_total,
    'page', v_page,
    'page_size', v_page_size
  );
end;
$$;

revoke execute on function public.list_contracts(text,text,uuid,uuid,date,date,integer,integer)
  from public, anon;
grant execute on function public.list_contracts(text,text,uuid,uuid,date,date,integer,integer)
  to authenticated, service_role;

-- SNAPSHOT_WRITER_DEFERRED_TO_FUTURE_REVIEWED_MIGRATION
-- No ONLINE_CATALOG, no per-course price/discount, no backfill.
commit;
