-- FASE 2.8A.6.4.8 — CONTRACT SNAPSHOT WRITER SMOKE
-- Synthetic users, roles and domain fixtures are created inside this transaction.
-- No Production execution is authorized. No COMMIT is present by design.
begin;

do $$
declare
  v_template public.sales%rowtype;
  v_owner uuid := gen_random_uuid();
  v_nonowner uuid := gen_random_uuid();
  v_no_perm uuid := gen_random_uuid();
  v_owner_role uuid;
  v_nonowner_role uuid;
  v_view_all_perm uuid;
  v_create_perm uuid;
  v_issue_perm uuid;
  v_document_perm uuid;
  v_enrollment_perm uuid;
  v_stage uuid;
  v_person uuid;
  v_contractor uuid;
  v_lead uuid;
  v_leads uuid[] := array[]::uuid[];
  v_sales uuid[] := array[]::uuid[];
  v_sale uuid;
  v_sale_multi uuid;
  v_sale_five uuid;
  v_sale_invalid uuid;
  v_contract uuid;
  v_projection jsonb;
  v_snapshot jsonb;
  v_expected_count integer;
  v_error text;
  v_before_contracts bigint;
  v_before_items bigint;
  v_before_audit bigint;
  v_i integer;
  v_course_ids uuid[];
  v_course_id uuid;
  v_other_course uuid;
begin
  select * into v_template from public.sales order by created_at, id limit 1;
  select id into v_stage from public.crm_pipeline_stages where code = 'NEGOTIATION';
  if v_template.id is null or v_stage is null then
    raise exception 'Synthetic writer smoke requires a sale template and NEGOTIATION stage';
  end if;
  -- Use a scalar legacy/course template so the smoke does not depend on a
  -- particular commercial offer or price-plan fixture.
  v_template.offer_id := null;
  v_template.price_plan_id := null;
  v_template.offer_code_snapshot := null;
  v_template.offer_name_snapshot := null;
  v_template.offer_type_snapshot := null;
  v_template.price_plan_code_snapshot := null;
  v_template.payment_method_snapshot := null;
  v_template.pricing_model_snapshot := null;
  v_template.installment_count_snapshot := null;
  v_template.installment_amount_snapshot := null;
  v_template.cash_price_snapshot := null;
  v_template.enrollment_fee_snapshot := null;
  v_template.total_amount_snapshot := null;
  v_template.quantity_min_snapshot := null;
  v_template.quantity_max_snapshot := null;
  v_template.course_workload_snapshot := coalesce(v_template.course_workload_snapshot, 1);
  v_template.course_modality_snapshot := coalesce(v_template.course_modality_snapshot, 'ONLINE');

  select id into v_create_perm from public.permissions where code = 'contracts.create';
  select id into v_view_all_perm from public.permissions where code = 'contracts.view_all';
  select id into v_issue_perm from public.permissions where code = 'contracts.issue';
  select id into v_document_perm from public.permissions where code = 'contracts.documents.generate';
  select id into v_enrollment_perm from public.permissions where code = 'enrollments.create';
  if v_create_perm is null or v_view_all_perm is null or v_issue_perm is null
     or v_document_perm is null or v_enrollment_perm is null then
    raise exception 'Required permissions are missing';
  end if;

  insert into auth.users(id, email)
  values
    (v_owner, 'smoke-488-owner-' || v_owner || '@local.invalid'),
    (v_nonowner, 'smoke-488-nonowner-' || v_nonowner || '@local.invalid'),
    (v_no_perm, 'smoke-488-no-perm-' || v_no_perm || '@local.invalid');

  insert into public.roles(code, name)
  values ('SMOKE_488_OWNER_' || upper(replace(v_owner::text, '-', '')), 'Smoke 488 owner')
  returning id into v_owner_role;
  insert into public.roles(code, name)
  values ('SMOKE_488_NONOWNER_' || upper(replace(v_nonowner::text, '-', '')), 'Smoke 488 non-owner')
  returning id into v_nonowner_role;

  insert into public.role_permissions(role_id, permission_id)
  values
    (v_owner_role, v_create_perm), (v_owner_role, v_view_all_perm),
    (v_owner_role, v_issue_perm), (v_owner_role, v_document_perm),
    (v_owner_role, v_enrollment_perm), (v_nonowner_role, v_create_perm);
  insert into public.user_roles(user_id, role_id)
  values (v_owner, v_owner_role), (v_nonowner, v_nonowner_role);

  insert into public.people(full_name, created_by, updated_by)
  values ('SMOKE 488 PERSON', v_owner, v_owner)
  returning id into v_person;
  insert into public.people(full_name, created_by, updated_by)
  values ('SMOKE 488 CONTRACTOR', v_owner, v_owner)
  returning id into v_contractor;

  select count(*) into v_before_contracts from public.contracts;
  select count(*) into v_before_items from public.contract_items;
  select count(*) into v_before_audit from public.audit_logs;

  -- Helper to create a synthetic lead and a sale from the current schema row.
  -- Each lead gets a distinct id; all changes are discarded by ROLLBACK.
  for v_i in 1..7 loop
    insert into public.crm_leads(
      lead_code, person_id, stage_id, owner_user_id, status, temperature, created_by, updated_by
    ) values (
      'SMOKE-488-' || v_i || '-' || replace(v_owner::text, '-', ''),
      v_person, v_stage, v_owner, 'OPEN', 'HOT', v_owner, v_owner
    ) returning id into v_lead;
    v_leads := array_append(v_leads, v_lead);

    v_template.id := gen_random_uuid();
    v_template.sale_code := 'VND-4880-' || lpad(v_i::text, 6, '0');
    v_template.lead_id := v_leads[v_i];
    v_template.seller_user_id := v_owner;
    v_template.created_by := v_owner;
    v_template.updated_by := v_owner;
    v_template.status := 'CONFIRMED';
    v_template.canceled_at := null;
    v_template.canceled_by := null;
    v_template.cancellation_reason := null;
    -- net_value is GENERATED ALWAYS and must be omitted from the insert list.
    insert into public.sales (
      id, sale_code, status, lead_id, person_id, student_id, course_id,
      course_name_snapshot, course_price_snapshot, course_workload_snapshot,
      course_modality_snapshot, seller_user_id, sale_date, gross_value,
      discount_value, payment_method, installments, commercial_notes,
      canceled_at, canceled_by, cancellation_reason, created_by, updated_by,
      offer_id, price_plan_id, offer_code_snapshot, offer_name_snapshot,
      offer_type_snapshot, price_plan_code_snapshot, payment_method_snapshot,
      pricing_model_snapshot, installment_count_snapshot, installment_amount_snapshot,
      quantity_min_snapshot, quantity_max_snapshot, cash_price_snapshot,
      enrollment_fee_snapshot, total_amount_snapshot
    ) values (
      v_template.id, v_template.sale_code, v_template.status, v_template.lead_id,
      v_template.person_id, v_template.student_id, v_template.course_id,
      v_template.course_name_snapshot, v_template.course_price_snapshot,
      v_template.course_workload_snapshot, v_template.course_modality_snapshot,
      v_template.seller_user_id, v_template.sale_date, v_template.gross_value,
      v_template.discount_value, v_template.payment_method, v_template.installments,
      v_template.commercial_notes, v_template.canceled_at, v_template.canceled_by,
      v_template.cancellation_reason, v_template.created_by, v_template.updated_by,
      v_template.offer_id, v_template.price_plan_id, v_template.offer_code_snapshot,
      v_template.offer_name_snapshot, v_template.offer_type_snapshot,
      v_template.price_plan_code_snapshot, v_template.payment_method_snapshot,
      v_template.pricing_model_snapshot, v_template.installment_count_snapshot,
      v_template.installment_amount_snapshot, v_template.quantity_min_snapshot,
      v_template.quantity_max_snapshot, v_template.cash_price_snapshot,
      v_template.enrollment_fee_snapshot, v_template.total_amount_snapshot
    );
    v_sales := array_append(v_sales, v_template.id);
  end loop;

  -- LEGACY: zero Sale Items produces one synthetic Contract Item and a one-entry
  -- frozen snapshot, without querying the live catalog.
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  v_contract := (public.create_contract_from_sale(v_sales[1], v_contractor, 'legacy writer smoke')->>'contract_id')::uuid;
  if (select count(*) from public.contract_items where contract_id = v_contract) <> 1
     or (select count(*) from public.contract_items where contract_id = v_contract and sale_item_id is null) <> 1
     or (select jsonb_array_length(courses_snapshot) from public.contracts where id = v_contract) <> 1 then
    raise exception 'LEGACY projection did not materialize one synthetic item';
  end if;

  -- COURSE: one Sale Item is copied field-for-field to one Contract Item.
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) select v_sales[2], 1, c.id, c.code, c.name, coalesce(c.workload_hours, 1), c.modality, v_owner
    from public.courses c
   where c.id = v_template.course_id;
  v_contract := (public.create_contract_from_sale(v_sales[2], v_contractor, null)->>'contract_id')::uuid;
  if (select count(*) from public.contract_items where contract_id = v_contract) <> 1
     or (select count(*) from public.contract_items where contract_id = v_contract and sale_item_id is not null) <> 1
     or (select course_id from public.contract_items where contract_id = v_contract)
        is distinct from (select course_id from public.sale_items where sale_id = v_sales[2]) then
    raise exception 'COURSE item provenance mismatch';
  end if;
  if (select courses_snapshot from public.contracts where id = v_contract)
     <> (select jsonb_agg(jsonb_build_object(
          'position', 1, 'course_id', course_id::text,
          'course_code_snapshot', course_code_snapshot,
          'course_name_snapshot', course_name_snapshot,
          'course_workload_snapshot', course_workload_snapshot,
          'course_modality_snapshot', course_modality_snapshot
        )) from public.sale_items where sale_id = v_sales[2]) then
    raise exception 'COURSE frozen snapshot mismatch';
  end if;

  -- ONLINE_CATALOG projection: 1, 2 and 5 items are constructible and validated,
  -- but the real writer must reject all ONLINE_CATALOG calls.
  update public.sales
     set offer_type_snapshot = 'ONLINE_CATALOG'
   where id in (v_sales[3], v_sales[4], v_sales[5]);

  select array_agg(id order by code, id) into v_course_ids
    from (select id, code from public.courses order by code, id limit 5) courses;
  if coalesce(array_length(v_course_ids, 1), 0) < 5 then
    raise exception 'Five synthetic course fixtures are required';
  end if;
  select id into v_other_course
    from public.courses
   where id <> v_template.course_id
   order by code, id
   limit 1;
  if v_other_course is null then
    raise exception 'A second course fixture is required';
  end if;

  for v_i in 1..5 loop
    insert into public.sale_items(
      sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
      course_workload_snapshot, course_modality_snapshot, created_by
    ) select v_sales[case when v_i = 1 then 3 when v_i = 2 then 4 when v_i = 3 then 5 else 6 end],
             v_i, c.id, c.code, c.name, coalesce(c.workload_hours, 1), c.modality, v_owner
      from public.courses c where c.id = v_course_ids[v_i];
  end loop;
  -- The loop above intentionally makes the first three sales 1/2/3-item
  -- projections; remove accidental cross-sale rows and recreate deterministic
  -- 2/5 fixtures below.
  delete from public.sale_items where sale_id in (v_sales[4], v_sales[5], v_sales[6]);
  for v_i in 1..2 loop
    insert into public.sale_items(
      sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
      course_workload_snapshot, course_modality_snapshot, created_by
    ) select v_sales[4], v_i, c.id, c.code, c.name, coalesce(c.workload_hours, 1), c.modality, v_owner
      from public.courses c where c.id = v_course_ids[v_i];
  end loop;
  for v_i in 1..5 loop
    insert into public.sale_items(
      sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
      course_workload_snapshot, course_modality_snapshot, created_by
    ) select v_sales[5], v_i, c.id, c.code, c.name, coalesce(c.workload_hours, 1), c.modality, v_owner
      from public.courses c where c.id = v_course_ids[v_i];
  end loop;
  for v_sale_multi in select unnest(array[v_sales[3], v_sales[4], v_sales[5]]) loop
    v_projection := public._build_contract_items_from_sale(v_sale_multi);
    v_expected_count := case when v_sale_multi=v_sales[3] then 1 when v_sale_multi=v_sales[4] then 2 else 5 end;
    if (v_projection->>'item_count')::integer <> v_expected_count then
      raise exception 'ONLINE_CATALOG projection cardinality mismatch';
    end if;
    begin
      perform public.create_contract_from_sale(v_sale_multi, v_contractor, null);
      raise exception 'ONLINE_CATALOG contract gate was bypassed';
    exception when others then
      v_error := sqlerrm;
      if v_error not like '%ONLINE_CATALOG contract creation is not enabled%' then raise; end if;
    end;
  end loop;

  -- Primary course and position failures occur before any contract INSERT.
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) select v_sales[7], 2, c.id, c.code, c.name, coalesce(c.workload_hours, 1), c.modality, v_owner
    from public.courses c where c.id = v_template.course_id;
  begin
    perform public._build_contract_items_from_sale(v_sales[7]);
    raise exception 'Non-contiguous positions were accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%contiguous%' then raise; end if;
  end;

  delete from public.sale_items where sale_id = v_sales[7];
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) select v_sales[7], 1, c.id, c.code, c.name, coalesce(c.workload_hours, 1), c.modality, v_owner
    from public.courses c where c.id = v_other_course;
  begin
    perform public._build_contract_items_from_sale(v_sales[7]);
    raise exception 'Primary course absence was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%primary course%' then raise; end if;
  end;

  -- RBAC and ownership.
  perform set_config('request.jwt.claim.sub', v_no_perm::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_no_perm::text, 'role', 'authenticated')::text, true);
  begin
    perform public.create_contract_from_sale(v_sales[7], v_contractor, null);
    raise exception 'No-permission actor was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%contracts.create%' then raise; end if;
  end;

  perform set_config('request.jwt.claim.sub', v_nonowner::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_nonowner::text, 'role', 'authenticated')::text, true);
  begin
    perform public.create_contract_from_sale(v_sales[7], v_contractor, null);
    raise exception 'Non-owner actor was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%not sale seller%' then raise; end if;
  end;

  -- Static defense-in-depth checks for V1 document and singular enrollment.
  if pg_get_functiondef('public.issue_contract(uuid)'::regprocedure) not like '%Multi-course contracts require CONTRACT_PF_V2 approval%'
     or pg_get_functiondef('public.get_or_create_contract_document_draft(uuid,text,text,jsonb)'::regprocedure) not like '%Multi-course contracts require CONTRACT_PF_V2 approval%'
     or pg_get_functiondef('public.create_contract_document_draft(uuid,text,text,jsonb)'::regprocedure) not like '%Multi-course contracts require CONTRACT_PF_V2 approval%'
     or pg_get_functiondef('public._create_enrollment_from_signed_contract(uuid)'::regprocedure) not like '%Multi-course contracts cannot create a singular enrollment%' then
    raise exception 'Backend multi-course safety gates are incomplete';
  end if;

  if (select count(*) from public.contracts) <> v_before_contracts + 2
     or (select count(*) from public.contract_items) <> v_before_items + 2
     or (select count(*) from public.audit_logs) <> v_before_audit + 2 then
    raise exception 'Unexpected persisted delta before rollback';
  end if;

  perform set_config('request.jwt.claim.sub', null, true);
  perform set_config('request.jwt.claims', null, true);
  raise notice 'contract snapshot writer smoke passed';
end;
$$;

rollback;
