-- FASE 2.8A.6.4.7 — CONTRACT SNAPSHOT SMOKE
-- Structural, validation, security, ownership and read-compatibility checks.
-- Every fixture, role assignment and JWT claim is contained in this
-- transaction and discarded by the final ROLLBACK. No COMMIT. No Production
-- write, no document/hash mutation, no backfill, no persistent fixture.
begin;

do $$
declare
  v_template record;
  v_owner_actor uuid;
  v_nonowner_actor uuid;
  v_no_perm_actor uuid;
  v_view_perm uuid;
  v_view_all_perm uuid;
  v_temp_view_role uuid;
  v_temp_view_all_role uuid;
  v_temp_lead uuid;
  v_temp_sale uuid;
  v_stage_id uuid;
  v_lead_code text;
  v_sale_code text;
  v_temp_contract uuid;
  v_temp_code text;
  v_course_a uuid;
  v_course_b uuid;
  v_item_a uuid;
  v_item_b uuid;
  v_snapshot jsonb;
  v_immutable_probe jsonb;
  v_course jsonb;
  v_data json;
  v_first_contract text;
  v_error boolean;
  v_ok boolean;
  v_before_contracts integer;
  v_before_items integer;
  v_before_final_docs integer;
  v_before_doc_hashes text;
  v_before_exec_hashes text;
  v_code_seq integer := 990001;
begin
  -- ---------------------------------------------------------------------------
  -- 0. Adjacent-domain baseline: historical contracts must stay LEGACY.
  -- ---------------------------------------------------------------------------
  select count(*) into v_before_contracts from public.contracts;
  select count(*) into v_before_items from public.contract_items;
  select count(*) into v_before_final_docs
    from public.contract_documents where status = 'FINAL';
  select coalesce(string_agg(document_code || ':' || original_sha256 || ':' || canonical_payload_hash, '|' order by id), '')
    into v_before_doc_hashes from public.contract_documents;
  select coalesce(string_agg(id::text || ':' || status || ':' || coalesce(signed_sha256, ''), '|' order by id), '')
    into v_before_exec_hashes from public.contract_executions;

  if (select count(*) from public.contracts where courses_snapshot <> '[]'::jsonb) <> 0 then
    raise exception 'Historical contracts were backfilled';
  end if;

  -- ---------------------------------------------------------------------------
  -- 1. Column, pure validator and CHECK.
  -- ---------------------------------------------------------------------------
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'contracts'
      and column_name = 'courses_snapshot'
      and data_type = 'jsonb' and is_nullable = 'NO'
      and column_default = '''[]''::jsonb'
  ) then
    raise exception 'courses_snapshot column definition mismatch';
  end if;

  if (select count(*) from pg_constraint
      where conrelid = 'public.contracts'::regclass
        and conname = 'contracts_courses_snapshot_check'
        and contype = 'c') <> 1 then
    raise exception 'courses_snapshot CHECK is missing';
  end if;

  if not (select prosecdef is false and provolatile = 'i'
          from pg_proc where oid = 'public._validate_contract_courses_snapshot(jsonb)'::regprocedure) then
    raise exception 'Internal validator must be SECURITY INVOKER and IMMUTABLE';
  end if;

  -- PostgreSQL checks EXECUTE on a CHECK function at row-write time. Browser
  -- roles must not have it; the trusted service_role must keep it because it
  -- already has direct DML on public.contracts.
  if exists (
    select 1
    from pg_proc p
    cross join lateral aclexplode(p.proacl) a
    left join pg_roles r on r.oid = a.grantee
    where p.oid = 'public._validate_contract_courses_snapshot(jsonb)'::regprocedure
      and a.privilege_type = 'EXECUTE'
      and (a.grantee = 0 or r.rolname in ('anon', 'authenticated'))
  ) then
    raise exception 'Internal validator is executable by a browser role';
  end if;
  if not exists (
    select 1
    from pg_proc p
    cross join lateral aclexplode(p.proacl) a
    join pg_roles r on r.oid = a.grantee
    where p.oid = 'public._validate_contract_courses_snapshot(jsonb)'::regprocedure
      and a.privilege_type = 'EXECUTE'
      and r.rolname = 'service_role'
  ) then
    raise exception 'Internal validator EXECUTE was revoked from trusted service_role';
  end if;

  -- Effective privileges (owner inheritance included), not only the ACL text.
  if not has_function_privilege('postgres',
         'public._validate_contract_courses_snapshot(jsonb)', 'EXECUTE')
     or not has_function_privilege('service_role',
         'public._validate_contract_courses_snapshot(jsonb)', 'EXECUTE')
     or has_function_privilege('authenticated',
         'public._validate_contract_courses_snapshot(jsonb)', 'EXECUTE')
     or has_function_privilege('anon',
         'public._validate_contract_courses_snapshot(jsonb)', 'EXECUTE') then
    raise exception 'Validator effective EXECUTE privileges are incorrect';
  end if;

  v_course := jsonb_build_object(
    'position', 1,
    'course_id', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'course_code_snapshot', 'CUR-1',
    'course_name_snapshot', 'CURSO 1',
    'course_workload_snapshot', 120,
    'course_modality_snapshot', 'PRESENCIAL'
  );
  v_immutable_probe := jsonb_build_array(v_course);

  if not public._validate_contract_courses_snapshot('[]'::jsonb)
     or not public._validate_contract_courses_snapshot(v_immutable_probe) then
    raise exception 'Empty or single-course canonical snapshot was rejected';
  end if;

  select public._validate_contract_courses_snapshot(
    jsonb_agg(jsonb_build_object(
      'position', i,
      'course_id', ('aaaaaaaa-aaaa-4aaa-8aaa-' || lpad(i::text, 12, '0'))::uuid::text,
      'course_code_snapshot', 'CUR-' || i,
      'course_name_snapshot', 'CURSO ' || i,
      'course_workload_snapshot', 100 + i,
      'course_modality_snapshot', 'ONLINE'
    ) order by i)
  ) into v_ok
  from generate_series(1, 5) i;
  if not v_ok then
    raise exception 'Five-course canonical snapshot was rejected';
  end if;

  -- Optional fields may be explicit JSON null; unknown keys never may.
  if not public._validate_contract_courses_snapshot(jsonb_build_array(
       v_course || '{"course_code_snapshot":null,"course_workload_snapshot":null,"course_modality_snapshot":null}'::jsonb
     )) then
    raise exception 'Explicit null optional fields were rejected';
  end if;

  -- Positions are unique and strictly increasing, not necessarily contiguous.
  if not public._validate_contract_courses_snapshot(jsonb_build_array(
       v_course,
       jsonb_set(
         jsonb_set(v_course, '{position}', '3'::jsonb),
         '{course_id}', '"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"'::jsonb
       )
     )) then
    raise exception 'Non-contiguous canonical positions were rejected';
  end if;

  if public._validate_contract_courses_snapshot('"not-an-array"'::jsonb)
     or public._validate_contract_courses_snapshot('[3]'::jsonb)
     or public._validate_contract_courses_snapshot(jsonb_build_array(v_course - 'course_code_snapshot'))
     or public._validate_contract_courses_snapshot(jsonb_build_array(v_course || '{"price":10}'::jsonb))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{course_id}', '"NOT-A-UUID"'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{course_name_snapshot}', '"   "'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{position}', '0'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{position}', '-1'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{position}', '1.5'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          v_course,
          jsonb_set(v_course, '{course_id}', '"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          v_course,
          jsonb_set(v_course, '{position}', '2'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{position}', '2'::jsonb),
          jsonb_set(
            jsonb_set(v_course, '{position}', '1'::jsonb),
            '{course_id}', '"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"'::jsonb
          )
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{course_workload_snapshot}', '0'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{course_workload_snapshot}', '-10'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{course_workload_snapshot}', '1.5'::jsonb)
        ))
     or public._validate_contract_courses_snapshot(jsonb_build_array(
          jsonb_set(v_course, '{course_modality_snapshot}', '"EAD"'::jsonb)
        )) then
    raise exception 'Invalid JSONB element was accepted by the pure validator';
  end if;

  -- ---------------------------------------------------------------------------
  -- 2. In-transaction contract fixture (no real multi-course contract exists).
  -- ---------------------------------------------------------------------------
  select
    c.*,
    s.course_id as source_course_id,
    s.person_id as source_person_id,
    s.course_name_snapshot as source_sale_course_name,
    s.course_price_snapshot as source_course_price,
    s.seller_user_id as source_seller_user_id,
    s.payment_method as source_payment_method
  into v_template
  from public.contracts c
  join public.sales s on s.id = c.sale_id
  order by c.created_at
  limit 1;
  if v_template.id is null then
    raise exception 'No historical contract fixture available';
  end if;
  v_owner_actor := v_template.source_seller_user_id;

  -- Reuse the historical chain only as a template; never mutate it. A fresh
  -- lead and sale receive new codes so contracts.sale_id UNIQUE is respected.
  select id into v_stage_id
  from public.crm_pipeline_stages order by created_at limit 1;
  if v_stage_id is null then
    raise exception 'No CRM stage available for the temporary lead';
  end if;

  v_lead_code := 'LED-9999-' || lpad(v_code_seq::text, 6, '0');
  v_code_seq := v_code_seq + 1;
  insert into public.crm_leads(
    lead_code, person_id, stage_id, owner_user_id, status, created_by, updated_by
  ) values (
    v_lead_code, v_template.source_person_id, v_stage_id, v_owner_actor,
    'OPEN', v_owner_actor, v_owner_actor
  ) returning id into v_temp_lead;

  v_sale_code := 'VND-9999-' || lpad(v_code_seq::text, 6, '0');
  v_code_seq := v_code_seq + 1;
  insert into public.sales(
    sale_code, lead_id, person_id, student_id, course_id,
    course_name_snapshot, course_price_snapshot, seller_user_id, sale_date,
    gross_value, discount_value, payment_method, installments,
    created_by, updated_by
  ) values (
    v_sale_code, v_temp_lead, v_template.source_person_id, v_template.student_id,
    v_template.source_course_id, v_template.source_sale_course_name,
    v_template.source_course_price, v_owner_actor, current_date,
    v_template.gross_value_snapshot, v_template.discount_value_snapshot,
    v_template.source_payment_method, v_template.installments_snapshot,
    v_owner_actor, v_owner_actor
  ) returning id into v_temp_sale;

  if v_temp_sale is null then
    raise exception 'Temporary sale fixture was not created';
  end if;

  -- The new contract carries the frozen snapshot from creation: INSERT is not
  -- frozen, UPDATE is. No historical contract is ever written.
  v_temp_code := 'CTR-9999-' || lpad(v_code_seq::text, 6, '0');
  v_code_seq := v_code_seq + 1;
  insert into public.contracts (
    contract_code, sale_id, student_id, contractor_person_id, status,
    student_name_snapshot, contractor_name_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, gross_value_snapshot,
    discount_value_snapshot, net_value_snapshot, payment_method_snapshot,
    installments_snapshot, courses_snapshot, created_by, updated_by
  )
  values (
    v_temp_code, v_temp_sale, v_template.student_id,
    v_template.contractor_person_id, 'DRAFT',
    v_template.student_name_snapshot, v_template.contractor_name_snapshot,
    v_template.course_name_snapshot, v_template.course_workload_snapshot,
    v_template.course_modality_snapshot, v_template.gross_value_snapshot,
    v_template.discount_value_snapshot, v_template.net_value_snapshot,
    v_template.payment_method_snapshot, v_template.installments_snapshot,
    '[]'::jsonb, v_owner_actor, v_owner_actor
  ) returning id into v_temp_contract;

  if v_temp_contract is null then
    raise exception 'Temporary contract fixture was not created';
  end if;

  -- ---------------------------------------------------------------------------
  -- 3. CHECK behaviour through real INSERTs (all rejected writes are rolled
  --    back by subtransactions; the valid one is rolled back at the end).
  -- ---------------------------------------------------------------------------
  v_error := false;
  begin
    insert into public.contracts (
      contract_code, sale_id, student_id, contractor_person_id, status,
      student_name_snapshot, contractor_name_snapshot, course_name_snapshot,
      course_modality_snapshot, gross_value_snapshot, discount_value_snapshot,
      net_value_snapshot, payment_method_snapshot, installments_snapshot,
      courses_snapshot, created_by, updated_by
    ) values (
      'CTR-9999-' || lpad(v_code_seq::text, 6, '0'), v_temp_sale,
      v_template.student_id, v_template.contractor_person_id, 'DRAFT',
      v_template.student_name_snapshot, v_template.contractor_name_snapshot,
      v_template.course_name_snapshot, v_template.course_modality_snapshot,
      v_template.gross_value_snapshot, v_template.discount_value_snapshot,
      v_template.net_value_snapshot, v_template.payment_method_snapshot,
      v_template.installments_snapshot,
      jsonb_build_array(jsonb_build_object(
        'position', 1, 'course_id', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'course_name_snapshot', 'CURSO', 'course_workload_snapshot', 0
      )), v_owner_actor, v_owner_actor
    );
  exception when check_violation then v_error := true;
  end;
  if not v_error then raise exception 'Invalid workload passed the CHECK'; end if;
  v_code_seq := v_code_seq + 1;

  v_error := false;
  begin
    insert into public.contracts (
      contract_code, sale_id, student_id, contractor_person_id, status,
      student_name_snapshot, contractor_name_snapshot, course_name_snapshot,
      course_modality_snapshot, gross_value_snapshot, discount_value_snapshot,
      net_value_snapshot, payment_method_snapshot, installments_snapshot,
      courses_snapshot, created_by, updated_by
    ) values (
      'CTR-9999-' || lpad(v_code_seq::text, 6, '0'), v_temp_sale,
      v_template.student_id, v_template.contractor_person_id, 'DRAFT',
      v_template.student_name_snapshot, v_template.contractor_name_snapshot,
      v_template.course_name_snapshot, v_template.course_modality_snapshot,
      v_template.gross_value_snapshot, v_template.discount_value_snapshot,
      v_template.net_value_snapshot, v_template.payment_method_snapshot,
      v_template.installments_snapshot, '{"position":1}'::jsonb,
      v_owner_actor, v_owner_actor
    );
  exception when check_violation then v_error := true;
  end;
  if not v_error then raise exception 'Non-array snapshot passed the CHECK'; end if;

  -- ---------------------------------------------------------------------------
  -- 4. Immutability + DRAFT compatibility.
  -- ---------------------------------------------------------------------------
  -- The fixture starts with '[]'; writing a valid non-empty snapshot must be
  -- rejected by the guard. Updating '[]' to '[]' would be a no-op and would
  -- falsely pass, so the probe is deliberately different.
  v_error := false;
  begin
    update public.contracts set courses_snapshot = v_immutable_probe
    where id = v_temp_contract;
  exception when sqlstate '55000' then v_error := true;
  end;
  if not v_error then raise exception 'courses_snapshot was mutable'; end if;
  if (select courses_snapshot from public.contracts where id = v_temp_contract) <> '[]'::jsonb then
    raise exception 'Rejected snapshot update was not rolled back';
  end if;

  -- A legitimate DRAFT update must still work (guard compares only the JSONB).
  update public.contracts
     set contract_notes = 'SMOKE 487 NOTE', updated_by = v_owner_actor
   where id = v_temp_contract and status = 'DRAFT';
  if not found then raise exception 'Legitimate DRAFT update was blocked'; end if;

  -- Rewriting the same frozen value is not a change and must not be blocked.
  update public.contracts
     set courses_snapshot = courses_snapshot, contract_notes = 'SMOKE 487 NOOP'
   where id = v_temp_contract and status = 'DRAFT';
  if not found then raise exception 'No-op snapshot update was blocked'; end if;

  -- ---------------------------------------------------------------------------
  -- 5. Trigger hardening, RLS and unchanged grants.
  -- ---------------------------------------------------------------------------
  if (select count(*) from pg_trigger
      where tgrelid = 'public.contracts'::regclass
        and tgname = 'contracts_guard_courses_snapshot'
        and not tgisinternal) <> 1 then
    raise exception 'courses_snapshot guard trigger is missing';
  end if;

  if not (select prosecdef from pg_proc
          where oid = 'public.guard_contract_courses_snapshot()'::regprocedure) then
    raise exception 'Guard is not SECURITY DEFINER';
  end if;

  if exists (
    select 1 from pg_proc p
    cross join lateral aclexplode(p.proacl) a
    where p.oid = 'public.guard_contract_courses_snapshot()'::regprocedure
      and a.grantee in (0, (select oid from pg_roles where rolname = 'anon'),
                           (select oid from pg_roles where rolname = 'authenticated'),
                           (select oid from pg_roles where rolname = 'service_role'))
      and a.privilege_type = 'EXECUTE'
  ) then
    raise exception 'Guard is executable by an API role';
  end if;

  if not (select relrowsecurity from pg_class where oid = 'public.contracts'::regclass)
     or has_table_privilege('authenticated', 'public.contracts', 'SELECT') then
    raise exception 'contracts RLS or grants changed';
  end if;

  -- ---------------------------------------------------------------------------
  -- 6. RBAC actors and temporary roles (discarded by rollback).
  -- ---------------------------------------------------------------------------
  select id into v_view_perm from public.permissions where code = 'contracts.view';
  select id into v_view_all_perm from public.permissions where code = 'contracts.view_all';
  if v_view_perm is null or v_view_all_perm is null then
    raise exception 'Contract permissions are missing';
  end if;

  insert into public.roles(code, name)
  values ('SMOKE_487_VIEW', 'Smoke 487 View') returning id into v_temp_view_role;
  insert into public.roles(code, name)
  values ('SMOKE_487_VIEW_ALL', 'Smoke 487 View All') returning id into v_temp_view_all_role;
  insert into public.role_permissions(role_id, permission_id)
  values (v_temp_view_role, v_view_perm);
  insert into public.role_permissions(role_id, permission_id)
  values (v_temp_view_all_role, v_view_perm), (v_temp_view_all_role, v_view_all_perm);

  select u.id into v_nonowner_actor
  from auth.users u
  where not exists (
    select 1 from public.contracts c join public.sales s on s.id = c.sale_id
    where s.seller_user_id = u.id
  )
  order by u.id limit 1;

  select u.id into v_no_perm_actor
  from auth.users u
  where u.id not in (v_owner_actor, coalesce(v_nonowner_actor, v_owner_actor))
    and not exists (
      select 1 from public.user_roles ur
      join public.role_permissions rp on rp.role_id = ur.role_id
      join public.permissions p on p.id = rp.permission_id
      where ur.user_id = u.id and p.code = 'contracts.view'
    )
  order by u.id limit 1;

  if v_nonowner_actor is null or v_no_perm_actor is null then
    raise exception 'Smoke RBAC actors could not be selected';
  end if;

  insert into public.user_roles(user_id, role_id)
  values (v_owner_actor, v_temp_view_role), (v_nonowner_actor, v_temp_view_role);

  -- ---------------------------------------------------------------------------
  -- 7. Canonical in-transaction snapshot + Contract Items (no catalog lookup).
  -- ---------------------------------------------------------------------------
  select id into v_course_a from public.courses order by created_at limit 1;
  select id into v_course_b from public.courses
   where id <> (select id from public.courses order by created_at limit 1)
   order by created_at limit 1;
  if v_course_a is null or v_course_b is null then
    raise exception 'At least two courses are required for the multi-course fixture';
  end if;

  v_snapshot := jsonb_build_array(
    jsonb_build_object(
      'position', 1, 'course_id', v_course_a,
      'course_code_snapshot', 'SMK-A', 'course_name_snapshot', 'SNAPSHOT A',
      'course_workload_snapshot', 100, 'course_modality_snapshot', 'PRESENCIAL'
    ),
    jsonb_build_object(
      'position', 2, 'course_id', v_course_b,
      'course_code_snapshot', 'SMK-B', 'course_name_snapshot', 'SNAPSHOT B',
      'course_workload_snapshot', 120, 'course_modality_snapshot', 'ONLINE'
    )
  );

  -- Snapshot is frozen from creation: build the final fixture directly.
  delete from public.contracts where id = v_temp_contract;
  insert into public.contracts (
    contract_code, sale_id, student_id, contractor_person_id, status,
    student_name_snapshot, contractor_name_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, gross_value_snapshot,
    discount_value_snapshot, net_value_snapshot, payment_method_snapshot,
    installments_snapshot, courses_snapshot, created_by, updated_by
  )
  values (
    v_temp_code, v_temp_sale, v_template.student_id,
    v_template.contractor_person_id, 'DRAFT',
    v_template.student_name_snapshot, v_template.contractor_name_snapshot,
    v_template.course_name_snapshot, v_template.course_workload_snapshot,
    v_template.course_modality_snapshot, v_template.gross_value_snapshot,
    v_template.discount_value_snapshot, v_template.net_value_snapshot,
    v_template.payment_method_snapshot, v_template.installments_snapshot,
    v_snapshot, v_owner_actor, v_owner_actor
  ) returning id into v_temp_contract;

  -- Insert position 2 first: RPC ordering must be explicit, not insertion order.
  insert into public.contract_items(
    contract_id, position, course_id, course_code_snapshot,
    course_name_snapshot, course_workload_snapshot, course_modality_snapshot,
    created_by
  )
  values (
    v_temp_contract, 2, v_course_b, 'SMK-B', 'SNAPSHOT B', 120, 'ONLINE',
    v_owner_actor
  ) returning id into v_item_b;

  insert into public.contract_items(
    contract_id, position, course_id, course_code_snapshot,
    course_name_snapshot, course_workload_snapshot, course_modality_snapshot,
    created_by
  )
  values (
    v_temp_contract, 1, v_course_a, 'SMK-A', 'SNAPSHOT A', 100, 'PRESENCIAL',
    v_owner_actor
  ) returning id into v_item_a;

  if v_item_a is null or v_item_b is null then
    raise exception 'Temporary Contract Items were not created';
  end if;

  -- ---------------------------------------------------------------------------
  -- 8. Detail payload: additive keys, preserved legacy keys, real ordering.
  -- ---------------------------------------------------------------------------
  perform set_config('request.jwt.claim.sub', NULL, true);
  perform set_config('request.jwt.claims', NULL, true);
  v_error := false;
  begin
    perform public.get_contract_detail(v_temp_contract);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Anonymous detail read was accepted'; end if;

  perform set_config('request.jwt.claim.sub', v_no_perm_actor::text, true);
  perform set_config('request.jwt.claims',
    json_build_object('sub', v_no_perm_actor::text, 'role', 'authenticated')::text, true);
  v_error := false;
  begin
    perform public.get_contract_detail(v_temp_contract);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Actor without contracts.view was accepted'; end if;

  perform set_config('request.jwt.claim.sub', v_nonowner_actor::text, true);
  perform set_config('request.jwt.claims',
    json_build_object('sub', v_nonowner_actor::text, 'role', 'authenticated')::text, true);
  v_error := false;
  begin
    perform public.get_contract_detail(v_temp_contract);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Non-owner without view_all was accepted'; end if;

  perform set_config('request.jwt.claim.sub', v_owner_actor::text, true);
  perform set_config('request.jwt.claims',
    json_build_object('sub', v_owner_actor::text, 'role', 'authenticated')::text, true);

  v_data := public.get_contract_detail(v_temp_contract)::json;
  select (v_data::jsonb ?& array[
    'contract_id','contract_code','status','student_id','student_name',
    'course_name_snapshot','course_workload_snapshot','course_modality_snapshot',
    'gross_value_snapshot','discount_value_snapshot','net_value_snapshot',
    'courses_snapshot','items','item_count','sensitive'
  ]) into v_ok;
  if not v_ok then raise exception 'Detail payload lost a legacy or additive key'; end if;

  if (v_data::jsonb -> 'item_count')::integer <> 2
     or jsonb_array_length(v_data::jsonb -> 'items') <> 2
     or jsonb_array_length(v_data::jsonb -> 'courses_snapshot') <> 2 then
    raise exception 'Detail item_count / items / courses_snapshot mismatch';
  end if;
  if (v_data::jsonb -> 'items' -> 0 ->> 'position')::integer <> 1
     or (v_data::jsonb -> 'items' -> 1 ->> 'position')::integer <> 2 then
    raise exception 'Detail items were not ordered by position';
  end if;
  if (v_data::jsonb -> 'courses_snapshot' -> 0 ->> 'position')::integer <> 1
     or (v_data::jsonb -> 'courses_snapshot' -> 1 ->> 'position')::integer <> 2 then
    raise exception 'Frozen snapshot order was not canonical';
  end if;
  if exists (
    select 1 from jsonb_object_keys(v_data::jsonb -> 'items' -> 0) k
    where k ~* '(price|amount|discount|total|fee)'
  ) then
    raise exception 'Detail exposed monetary item data';
  end if;

  -- Historical contract: empty snapshot, zero items, scalar course intact.
  v_data := public.get_contract_detail(v_template.id)::json;
  if jsonb_array_length(v_data::jsonb -> 'courses_snapshot') <> 0
     or (v_data::jsonb -> 'item_count')::integer <> 0
     or coalesce(v_data::jsonb ->> 'course_name_snapshot', '') = '' then
    raise exception 'Historical contract lost its LEGACY shape';
  end if;

  -- ---------------------------------------------------------------------------
  -- 9. list_contracts: EXISTS course filter, one row per contract, pagination.
  -- ---------------------------------------------------------------------------
  -- Search by the synthetic code keeps this assertion independent of row count
  -- and of created_at ties in larger databases.
  v_data := public.list_contracts('CTR-9999-', null, null, v_course_b, null, null, 1, 100);
  if (select count(*) from jsonb_array_elements(v_data::jsonb -> 'data') d
      where d.value ->> 'contract_id' = v_temp_contract::text) <> 1 then
    raise exception 'EXISTS course filter duplicated or missed the contract';
  end if;
  if not exists (
    select 1 from jsonb_array_elements(v_data::jsonb -> 'data') d
    where d.value ->> 'contract_id' = v_temp_contract::text
      and (d.value ->> 'item_count')::integer = 2
      and d.value ->> 'course_display_mode' = 'MULTIPLE'
      and d.value ->> 'course_summary' = '2 cursos'
  ) then
    raise exception 'List summary projection mismatch';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_data::jsonb -> 'data') d
    cross join lateral jsonb_object_keys(d.value) k
    where d.value ->> 'contract_id' = v_temp_contract::text
      and k = 'courses_snapshot'
  ) then
    raise exception 'List exposed the full JSONB snapshot';
  end if;

  -- view_all makes the expected total deterministic for the pagination check.
  insert into public.user_roles(user_id, role_id)
  values (v_owner_actor, v_temp_view_all_role);

  v_data := public.list_contracts(null, null, null, null, null, null, 1, 1);
  if jsonb_array_length(v_data::jsonb -> 'data') <> 1
     or (v_data::jsonb ->> 'page')::integer <> 1
     or (v_data::jsonb ->> 'page_size')::integer <> 1
     or (v_data::jsonb ->> 'total')::bigint <> v_before_contracts + 1 then
    raise exception 'List pagination/total changed';
  end if;

  v_first_contract := v_data::jsonb -> 'data' -> 0 ->> 'contract_id';
  v_data := public.list_contracts(null, null, null, null, null, null, 2, 1);
  if v_data::jsonb -> 'data' -> 0 ->> 'contract_id' = v_first_contract then
    raise exception 'Paginated ordering is not stable';
  end if;

  -- Force a created_at tie: the documented id tie-breaker must keep pages
  -- deterministic instead of relying on physical row order.
  update public.contracts set created_at = v_template.created_at
   where id = v_temp_contract;
  v_data := public.list_contracts(null, null, null, null, null, null, 1, 1);
  if v_data::jsonb -> 'data' -> 0 ->> 'contract_id' <> (
    select c.id::text from public.contracts c
    order by c.created_at desc, c.id desc
    limit 1
  ) then
    raise exception 'Tied created_at pagination is not deterministic';
  end if;

  insert into public.user_roles(user_id, role_id)
  values (v_nonowner_actor, v_temp_view_all_role);
  v_data := public.list_contracts(null, null, null, v_course_b, null, null, 1, 100);
  if (select count(*) from jsonb_array_elements(v_data::jsonb -> 'data') d
      where d.value ->> 'contract_id' = v_temp_contract::text) <> 1 then
    raise exception 'contracts.view_all did not authorize the filtered read';
  end if;

  -- ---------------------------------------------------------------------------
  -- 10. Adjacent domains unchanged. Claims cleared before rollback.
  -- ---------------------------------------------------------------------------
  perform set_config('request.jwt.claim.sub', NULL, true);
  perform set_config('request.jwt.claims', NULL, true);

  if (select count(*) from public.contracts) <> v_before_contracts + 1
     or (select count(*) from public.contract_items) <> v_before_items + 2
     or (select count(*) from public.contract_documents where status = 'FINAL') <> v_before_final_docs then
    raise exception 'Adjacent domain count changed unexpectedly';
  end if;
  if coalesce((select string_agg(document_code || ':' || original_sha256 || ':' || canonical_payload_hash, '|' order by id)
               from public.contract_documents), '') <> v_before_doc_hashes
     or coalesce((select string_agg(id::text || ':' || status || ':' || coalesce(signed_sha256, ''), '|' order by id)
                  from public.contract_executions), '') <> v_before_exec_hashes then
    raise exception 'Document or execution hashes changed';
  end if;

  raise notice 'contract snapshot smoke passed';
end;
$$;

rollback;
