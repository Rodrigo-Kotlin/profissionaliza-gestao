-- FASE 2.8A.6.4.10 — LEGACY CONTRACT ACADEMIC COMPATIBILITY
-- Forward-only correction for the writer introduced by migration
-- 20261130090000 (2.8A.6.4.8). The public RPCs, their signatures, grants and
-- return envelopes are unchanged. Only the internal projection is replaced.
--
-- Why this exists:
--   The writer in 2.8A.6.3 (and earlier) built non-commercial contracts from
--   the live course row (courses.modality / courses.workload_hours). Migration
--   46 started requiring the Sale academic snapshots to be complete, which
--   rejects historical sales whose modality/workload snapshots are null even
--   though their course relation is valid.
--
-- Safe rule:
--   Fallback is allowed only for a legacy sale (zero sale_items and no
--   offer_id), only for missing values, and only when the live course provides
--   an unambiguous contract-compatible modality. Explicit snapshots always
--   win. Invalid snapshots and ambiguous course modalities are rejected, never
--   guessed.
begin;

create or replace function public._build_contract_items_from_sale(p_sale_id uuid)
returns jsonb
language plpgsql
security definer
stable
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_sale record;
  v_item_count integer;
  v_projection jsonb;
  v_snapshot jsonb;
  v_primary_exists boolean;
  v_course record;
  v_modality text;
  v_workload integer;
begin
  select *
    into v_sale
    from public.sales
   where id = p_sale_id;

  if v_sale is null then
    raise exception 'Sale not found' using errcode = 'P0002';
  end if;

  select count(*)::integer
    into v_item_count
    from public.sale_items
   where sale_id = p_sale_id;

  if v_item_count = 0 then
    -- LEGACY model: zero Sale Items. The sale must identify a course and a
    -- non-blank name. Academic snapshots that are present must already be
    -- valid; explicit values are never replaced by catalog data.
    if v_sale.course_id is null
       or v_sale.course_name_snapshot is null
       or trim(v_sale.course_name_snapshot) = '' then
      raise exception 'Legacy sale academic snapshots are incomplete' using errcode = '22023';
    end if;

    if v_sale.course_modality_snapshot is not null
       and v_sale.course_modality_snapshot not in ('PRESENCIAL', 'ONLINE', 'HIBRIDO') then
      raise exception 'Legacy sale modality snapshot is invalid' using errcode = '22023';
    end if;

    if v_sale.course_workload_snapshot is not null
       and v_sale.course_workload_snapshot <= 0 then
      raise exception 'Legacy sale workload snapshot is invalid' using errcode = '22023';
    end if;

    v_modality := v_sale.course_modality_snapshot;
    v_workload := v_sale.course_workload_snapshot;

    if v_modality is null or v_workload is null then
      -- Only the historical, non-commercial, zero-item sale may use the
      -- course catalog as a fallback. A commercial sale with zero items is an
      -- inconsistent state and must fail explicitly.
      if v_sale.offer_id is not null then
        raise exception 'Commercial sale academic snapshots are incomplete' using errcode = '22023';
      end if;

      select *
        into v_course
        from public.courses
       where id = v_sale.course_id;

      if v_course is null then
        raise exception 'Legacy sale course not found' using errcode = 'P0002';
      end if;

      if v_modality is null then
        v_modality := v_course.modality;
        if v_modality is null
           or v_modality not in ('PRESENCIAL', 'ONLINE', 'HIBRIDO') then
          raise exception 'Legacy sale course modality is not contract-compatible' using errcode = '22023';
        end if;
      end if;

      if v_workload is null then
        v_workload := v_course.workload_hours;
        if v_workload is not null and v_workload <= 0 then
          raise exception 'Legacy sale course workload is invalid' using errcode = '22023';
        end if;
      end if;
    end if;

    v_projection := jsonb_build_array(jsonb_build_object(
      'position', 1,
      'sale_item_id', null,
      'course_id', v_sale.course_id::text,
      'course_code_snapshot', null,
      'course_name_snapshot', v_sale.course_name_snapshot,
      'course_workload_snapshot', v_workload,
      'course_modality_snapshot', v_modality
    ));
  else
    if v_item_count > 5 then
      raise exception 'A sale may contain at most five Sale Items' using errcode = '22023';
    end if;

    select exists (
      select 1
        from public.sale_items si
       where si.sale_id = p_sale_id
         and si.course_id = v_sale.course_id
    ) into v_primary_exists;

    if not v_primary_exists then
      raise exception 'Sale primary course is not present in Sale Items' using errcode = '22023';
    end if;

    if exists (
      select 1
        from public.sale_items si
       where si.sale_id = p_sale_id
       group by si.course_id
      having count(*) > 1
    ) then
      raise exception 'Sale Item courses must be unique' using errcode = '22023';
    end if;

    if exists (
      select 1
        from (
          select
            si.position,
            row_number() over (order by si.position, si.id)::integer as expected_position
          from public.sale_items si
          where si.sale_id = p_sale_id
        ) ordered
       where ordered.position <> ordered.expected_position
    ) then
      raise exception 'Sale Item positions must be contiguous from one' using errcode = '22023';
    end if;

    if exists (
      select 1
        from public.sale_items si
       where si.sale_id = p_sale_id
         and (
           si.position < 1
           or si.course_id is null
           or si.course_name_snapshot is null
           or trim(si.course_name_snapshot) = ''
           or (si.course_workload_snapshot is not null and si.course_workload_snapshot <= 0)
           or si.course_modality_snapshot is null
           or si.course_modality_snapshot not in ('PRESENCIAL', 'ONLINE', 'HIBRIDO')
         )
    ) then
      raise exception 'Sale Item academic snapshots are invalid' using errcode = '22023';
    end if;

    v_projection := (
      select jsonb_agg(jsonb_build_object(
        'position', si.position,
        'sale_item_id', si.id,
        'course_id', si.course_id::text,
        'course_code_snapshot', si.course_code_snapshot,
        'course_name_snapshot', si.course_name_snapshot,
        'course_workload_snapshot', si.course_workload_snapshot,
        'course_modality_snapshot', si.course_modality_snapshot
      ) order by si.position, si.id)
      from public.sale_items si
      where si.sale_id = p_sale_id
    );
  end if;

  v_snapshot := (
    select jsonb_agg(jsonb_build_object(
      'position', item -> 'position',
      'course_id', item -> 'course_id',
      'course_code_snapshot', item -> 'course_code_snapshot',
      'course_name_snapshot', item -> 'course_name_snapshot',
      'course_workload_snapshot', item -> 'course_workload_snapshot',
      'course_modality_snapshot', item -> 'course_modality_snapshot'
    ) order by (item ->> 'position')::integer, item ->> 'course_id')
    from jsonb_array_elements(v_projection) as elements(item)
  );

  if not public._validate_contract_courses_snapshot(v_snapshot) then
    raise exception 'Contract academic snapshot projection is invalid' using errcode = '22023';
  end if;

  return jsonb_build_object(
    'projection', v_projection,
    'snapshot', v_snapshot,
    'item_count', jsonb_array_length(v_projection)
  );
end;
$$;

revoke all on function public._build_contract_items_from_sale(uuid)
  from public, anon, authenticated, service_role;

comment on function public._build_contract_items_from_sale(uuid) is
  'Internal deterministic Sale -> Contract Item projection. Legacy zero-item sales may fill only missing modality/workload from a valid, contract-compatible course. Explicit snapshots always win. No API execution.';

commit;
