-- FASE 2.8A.6.4.10 — LEGACY CONTRACT ACADEMIC COMPATIBILITY SMOKE
-- Synthetic users, roles, courses, sales and items are created inside this
-- transaction. No Production execution is authorized. No COMMIT is present.
--
-- Coverage:
--   1. LEGACY with both academic snapshots null -> course fallback
--   2. LEGACY with valid snapshots -> snapshot precedence over the catalog
--   3. LEGACY with a missing course -> explicit failure
--   4. LEGACY with an ambiguous course modality -> explicit failure
--   5. COURSE with one Sale Item -> item provenance preserved
--   6. MULTIPLE with two items -> projection built, writer gated
--   7. MULTIPLE with five items -> projection built, writer gated
--   8. Missing/inconsistent item count -> explicit failure
--   9. Client-tampered snapshot -> DB CHECK and frozen contract snapshot
--  10. Existing contract -> no duplicate
--  11. Repeated creation -> idempotent rejection, no extra rows
--  12. Contractual read failure -> explicit failure, no writes
--  13. No unexpected changes in related tables
begin;

do $$
declare
  v_owner uuid := gen_random_uuid();
  v_owner_role uuid;
  v_create_perm uuid;
  v_view_all_perm uuid;
  v_issue_perm uuid;
  v_document_perm uuid;
  v_enrollment_perm uuid;
  v_stage uuid;
  v_person uuid;
  v_student uuid;
  v_contractor uuid;
  v_lead uuid;
  v_suffix text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 8);
  v_course_primary uuid;
  v_course_alt uuid;
  v_course_ead uuid;
  v_course_second uuid;
  v_course_third uuid;
  v_course_fourth uuid;
  v_primary_code text := 'SMK10-P-' || v_suffix;
  v_alt_code text := 'SMK10-A-' || v_suffix;
  v_ead_code text := 'SMK10-E-' || v_suffix;
  v_second_code text := 'SMK10-S-' || v_suffix;
  v_third_code text := 'SMK10-T-' || v_suffix;
  v_fourth_code text := 'SMK10-F-' || v_suffix;
  v_sale_ids uuid[] := array[]::uuid[];
  v_specs jsonb;
  v_spec jsonb;
  v_sale uuid;
  v_sale_legacy_null uuid;
  v_sale_legacy_valid uuid;
  v_sale_legacy_missing_course uuid;
  v_sale_legacy_ambiguous uuid;
  v_sale_course uuid;
  v_sale_multi_two uuid;
  v_sale_multi_five uuid;
  v_sale_bad_position uuid;
  v_sale_bad_primary uuid;
  v_sale_bad_item_snapshot uuid;
  v_sale_legacy_partial_workload uuid;
  v_sale_legacy_partial_modality uuid;
  v_contract_null uuid;
  v_contract_valid uuid;
  v_contract_course uuid;
  v_contract_partial_workload uuid;
  v_contract_partial_modality uuid;
  v_projection jsonb;
  v_error text;
  v_course_attnum smallint;
  v_constraint text;
  v_i integer := 0;
  v_before_contracts bigint;
  v_before_items bigint;
  v_before_audit bigint;
  v_before_documents bigint;
  v_before_enrollments bigint;
  v_before_sale_items bigint;
  v_before_sales bigint;
  v_after_contracts bigint;
  v_after_items bigint;
  v_after_audit bigint;
  v_after_documents bigint;
  v_after_enrollments bigint;
  v_after_sale_items bigint;
  v_after_sales bigint;
begin
  select id into v_stage from public.crm_pipeline_stages order by position, id limit 1;
  if v_stage is null then
    raise exception 'Legacy compatibility smoke requires a CRM stage';
  end if;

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
  values (v_owner, 'smoke-410-owner-' || v_owner || '@local.invalid');

  insert into public.roles(code, name)
  values ('SMOKE_410_OWNER_' || upper(replace(v_owner::text, '-', '')), 'Smoke 410 owner')
  returning id into v_owner_role;

  insert into public.role_permissions(role_id, permission_id)
  values
    (v_owner_role, v_create_perm), (v_owner_role, v_view_all_perm),
    (v_owner_role, v_issue_perm), (v_owner_role, v_document_perm),
    (v_owner_role, v_enrollment_perm);
  insert into public.user_roles(user_id, role_id)
  values (v_owner, v_owner_role);

  insert into public.people(full_name, created_by, updated_by)
  values ('SMOKE 410 PERSON', v_owner, v_owner)
  returning id into v_person;
  insert into public.people(full_name, created_by, updated_by)
  values ('SMOKE 410 CONTRACTOR', v_owner, v_owner)
  returning id into v_contractor;

  insert into public.students(person_id, student_code, status, created_by)
  values (v_person, 'SMK10-STU-' || v_suffix, 'ATIVO', v_owner)
  returning id into v_student;

  insert into public.courses(code, name, modality, workload_hours, status, created_by)
  values
    (v_primary_code, 'SMOKE 410 PRIMARY', 'PRESENCIAL', 100, 'ACTIVE', v_owner),
    (v_alt_code, 'SMOKE 410 ALT', 'ONLINE', 120, 'ACTIVE', v_owner),
    (v_ead_code, 'SMOKE 410 EAD', 'EAD', 80, 'ACTIVE', v_owner),
    (v_second_code, 'SMOKE 410 SECOND', 'HIBRIDO', 60, 'ACTIVE', v_owner),
    (v_third_code, 'SMOKE 410 THIRD', 'PRESENCIAL', 40, 'ACTIVE', v_owner),
    (v_fourth_code, 'SMOKE 410 FOURTH', 'ONLINE', 30, 'ACTIVE', v_owner);

  select id into v_course_primary from public.courses where code = v_primary_code;
  select id into v_course_alt from public.courses where code = v_alt_code;
  select id into v_course_ead from public.courses where code = v_ead_code;
  select id into v_course_second from public.courses where code = v_second_code;
  select id into v_course_third from public.courses where code = v_third_code;
  select id into v_course_fourth from public.courses where code = v_fourth_code;

  v_specs := jsonb_build_array(
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', 'ONLINE', 'workload', 77),
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_ead, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_alt, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', 'PRESENCIAL', 'workload', null),
    jsonb_build_object('course', v_course_primary, 'modality', null, 'workload', 55)
  );

  for v_spec in select value from jsonb_array_elements(v_specs)
  loop
    v_i := v_i + 1;
    insert into public.crm_leads(
      lead_code, person_id, stage_id, owner_user_id, status, temperature, created_by, updated_by
    ) values (
      'SMK10-L' || v_i || '-' || v_suffix, v_person, v_stage, v_owner,
      'OPEN', 'HOT', v_owner, v_owner
    ) returning id into v_lead;

    insert into public.sales (
      sale_code, status, lead_id, person_id, student_id, course_id,
      course_name_snapshot, course_price_snapshot, course_workload_snapshot,
      course_modality_snapshot, seller_user_id, sale_date, gross_value,
      discount_value, payment_method, installments, created_by, updated_by
    ) values (
      'SMK10-S' || v_i || '-' || v_suffix, 'CONFIRMED', v_lead, v_person, v_student,
      (v_spec ->> 'course')::uuid, 'SMOKE 410 COURSE ' || v_i, 1000,
      nullif(v_spec ->> 'workload', '')::integer,
      nullif(v_spec ->> 'modality', ''),
      v_owner, current_date, 1000, 0, 'PIX', 1, v_owner, v_owner
    ) returning id into v_sale;

    v_sale_ids := array_append(v_sale_ids, v_sale);
  end loop;

  v_sale_legacy_null := v_sale_ids[1];
  v_sale_legacy_valid := v_sale_ids[2];
  v_sale_legacy_missing_course := v_sale_ids[3];
  v_sale_legacy_ambiguous := v_sale_ids[4];
  v_sale_course := v_sale_ids[5];
  v_sale_multi_two := v_sale_ids[6];
  v_sale_multi_five := v_sale_ids[7];
  v_sale_bad_position := v_sale_ids[8];
  v_sale_bad_primary := v_sale_ids[9];
  v_sale_bad_item_snapshot := v_sale_ids[10];
  v_sale_legacy_partial_workload := v_sale_ids[11];
  v_sale_legacy_partial_modality := v_sale_ids[12];

  -- COURSE: one valid Sale Item.
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) values (
    v_sale_course, 1, v_course_alt, v_alt_code, 'SMOKE 410 ALT', 120, 'ONLINE', v_owner
  );

  -- MULTIPLE 2 items.
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) values
    (v_sale_multi_two, 1, v_course_primary, v_primary_code, 'SMOKE 410 PRIMARY', 100, 'PRESENCIAL', v_owner),
    (v_sale_multi_two, 2, v_course_second, v_second_code, 'SMOKE 410 SECOND', 60, 'HIBRIDO', v_owner);

  -- MULTIPLE 5 items.
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) values
    (v_sale_multi_five, 1, v_course_primary, v_primary_code, 'SMOKE 410 PRIMARY', 100, 'PRESENCIAL', v_owner),
    (v_sale_multi_five, 2, v_course_second, v_second_code, 'SMOKE 410 SECOND', 60, 'HIBRIDO', v_owner),
    (v_sale_multi_five, 3, v_course_third, v_third_code, 'SMOKE 410 THIRD', 40, 'PRESENCIAL', v_owner),
    (v_sale_multi_five, 4, v_course_fourth, v_fourth_code, 'SMOKE 410 FOURTH', 30, 'ONLINE', v_owner),
    (v_sale_multi_five, 5, v_course_alt, v_alt_code, 'SMOKE 410 ALT', 120, 'ONLINE', v_owner);

  -- Inconsistent position (missing 1).
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) values (
    v_sale_bad_position, 2, v_course_primary, v_primary_code, 'SMOKE 410 PRIMARY', 100, 'PRESENCIAL', v_owner
  );

  -- Primary course missing from the item collection.
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) values (
    v_sale_bad_primary, 1, v_course_alt, v_alt_code, 'SMOKE 410 ALT', 120, 'ONLINE', v_owner
  );

  -- Item snapshot missing modality (not a LEGACY sale: no fallback allowed).
  insert into public.sale_items(
    sale_id, position, course_id, course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  ) values (
    v_sale_bad_item_snapshot, 1, v_course_primary, v_primary_code, 'SMOKE 410 PRIMARY', 50, null, v_owner
  );

  select count(*) into v_before_contracts from public.contracts;
  select count(*) into v_before_items from public.contract_items;
  select count(*) into v_before_audit from public.audit_logs;
  select count(*) into v_before_documents from public.contract_documents;
  select count(*) into v_before_enrollments from public.enrollments;
  select count(*) into v_before_sale_items from public.sale_items;
  select count(*) into v_before_sales from public.sales;

  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);

  -- 1. LEGACY with null modality and null workload: both are filled from a
  -- valid, contract-compatible course.
  v_contract_null := (public.create_contract_from_sale(
    v_sale_legacy_null, v_contractor, 'legacy null snapshot'
  ) ->> 'contract_id')::uuid;
  if (select course_modality_snapshot from public.contracts where id = v_contract_null) <> 'PRESENCIAL'
     or (select course_workload_snapshot from public.contracts where id = v_contract_null) <> 100 then
    raise exception 'LEGACY null snapshot fallback did not use the course';
  end if;
  if (select course_modality_snapshot from public.contract_items where contract_id = v_contract_null) <> 'PRESENCIAL'
     or (select course_workload_snapshot from public.contract_items where contract_id = v_contract_null) <> 100
     or (select sale_item_id from public.contract_items where contract_id = v_contract_null) is not null
     or (select course_code_snapshot from public.contract_items where contract_id = v_contract_null) is not null then
    raise exception 'LEGACY synthetic item did not preserve provenance rules';
  end if;

  -- 2. LEGACY with valid snapshots: the sale snapshot wins over the catalog.
  v_contract_valid := (public.create_contract_from_sale(
    v_sale_legacy_valid, v_contractor, 'legacy valid snapshot'
  ) ->> 'contract_id')::uuid;
  if (select course_modality_snapshot from public.contracts where id = v_contract_valid) <> 'ONLINE'
     or (select course_workload_snapshot from public.contracts where id = v_contract_valid) <> 77
     or (select course_modality_snapshot from public.contract_items where contract_id = v_contract_valid) <> 'ONLINE'
     or (select course_workload_snapshot from public.contract_items where contract_id = v_contract_valid) <> 77 then
    raise exception 'LEGACY valid snapshot was overwritten by the catalog';
  end if;

  -- 5. COURSE with one Sale Item.
  v_contract_course := (public.create_contract_from_sale(
    v_sale_course, v_contractor, 'course item'
  ) ->> 'contract_id')::uuid;
  if (select count(*) from public.contract_items where contract_id = v_contract_course) <> 1
     or (select sale_item_id from public.contract_items where contract_id = v_contract_course)
        is distinct from (select id from public.sale_items where sale_id = v_sale_course)
     or (select course_modality_snapshot from public.contract_items where contract_id = v_contract_course) <> 'ONLINE' then
    raise exception 'COURSE item provenance mismatch';
  end if;

  -- Extra E1. LEGACY with only the workload missing.
  v_contract_partial_workload := (public.create_contract_from_sale(
    v_sale_legacy_partial_workload, v_contractor, 'partial workload'
  ) ->> 'contract_id')::uuid;
  if (select course_modality_snapshot from public.contracts where id = v_contract_partial_workload) <> 'PRESENCIAL'
     or (select course_workload_snapshot from public.contracts where id = v_contract_partial_workload) <> 100 then
    raise exception 'LEGACY partial workload fallback failed';
  end if;

  -- Extra E2. LEGACY with only the modality missing.
  v_contract_partial_modality := (public.create_contract_from_sale(
    v_sale_legacy_partial_modality, v_contractor, 'partial modality'
  ) ->> 'contract_id')::uuid;
  if (select course_modality_snapshot from public.contracts where id = v_contract_partial_modality) <> 'PRESENCIAL'
     or (select course_workload_snapshot from public.contracts where id = v_contract_partial_modality) <> 55 then
    raise exception 'LEGACY partial modality fallback failed';
  end if;

  -- 3. LEGACY with a missing course. The FK is dropped only inside this
  -- rollback-only transaction to represent historical orphan data.
  select a.attnum into v_course_attnum
    from pg_attribute a
   where a.attrelid = 'public.sales'::regclass
     and a.attname = 'course_id'
     and not a.attisdropped;
  select c.conname into v_constraint
    from pg_constraint c
   where c.conrelid = 'public.sales'::regclass
     and c.contype = 'f'
     and c.conkey = array[v_course_attnum];
  if v_constraint is null then
    raise exception 'sales.course_id foreign key not found';
  end if;
  execute format('alter table public.sales drop constraint %I', v_constraint);
  update public.sales
     set course_id = gen_random_uuid()
   where id = v_sale_legacy_missing_course;
  begin
    perform public._build_contract_items_from_sale(v_sale_legacy_missing_course);
    raise exception 'Missing legacy course was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Legacy sale course not found%' then raise; end if;
  end;

  -- 4. LEGACY with an ambiguous course modality (EAD is valid for the catalog
  -- but not for contract snapshots).
  begin
    perform public.create_contract_from_sale(v_sale_legacy_ambiguous, v_contractor, null);
    raise exception 'Ambiguous course modality was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Legacy sale course modality is not contract-compatible%' then raise; end if;
  end;

  -- 6 and 7. MULTIPLE projections are structurally buildable, but the writer
  -- must stop before any contract or item is inserted.
  v_projection := public._build_contract_items_from_sale(v_sale_multi_two);
  if (v_projection ->> 'item_count')::integer <> 2 then
    raise exception 'Two-item projection cardinality mismatch';
  end if;
  begin
    perform public.create_contract_from_sale(v_sale_multi_two, v_contractor, null);
    raise exception 'Two-item MULTIPLE contract was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%CONTRACT_PF_V2%' then raise; end if;
  end;

  v_projection := public._build_contract_items_from_sale(v_sale_multi_five);
  if (v_projection ->> 'item_count')::integer <> 5 then
    raise exception 'Five-item projection cardinality mismatch';
  end if;
  begin
    perform public.create_contract_from_sale(v_sale_multi_five, v_contractor, null);
    raise exception 'Five-item MULTIPLE contract was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%CONTRACT_PF_V2%' then raise; end if;
  end;

  -- 8. Inconsistent item count/order.
  begin
    perform public._build_contract_items_from_sale(v_sale_bad_position);
    raise exception 'Non-contiguous positions were accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%contiguous%' then raise; end if;
  end;
  begin
    perform public._build_contract_items_from_sale(v_sale_bad_primary);
    raise exception 'Missing primary course was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%primary course%' then raise; end if;
  end;

  -- Snapshot null in a COURSE sale is not a LEGACY sale and must not fall back.
  begin
    perform public.create_contract_from_sale(v_sale_bad_item_snapshot, v_contractor, null);
    raise exception 'Null COURSE item snapshot was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Sale Item academic snapshots are invalid%' then raise; end if;
  end;

  -- 9. Client-tampered snapshot. Unsupported values are blocked by the DB
  -- CHECK; allowed values changed after creation do not alter the frozen
  -- contract snapshot.
  begin
    update public.sales
       set course_modality_snapshot = 'EAD'
     where id = v_sale_legacy_valid;
    raise exception 'Unsupported modality snapshot was accepted';
  exception when check_violation then
    null;
  end;
  update public.sales
     set course_modality_snapshot = 'PRESENCIAL',
         course_workload_snapshot = 999
   where id = v_sale_legacy_valid;
  if (select course_modality_snapshot from public.contracts where id = v_contract_valid) <> 'ONLINE'
     or (select course_workload_snapshot from public.contracts where id = v_contract_valid) <> 77 then
    raise exception 'Frozen contract snapshot changed after a Sale update';
  end if;

  -- 10. Existing contract, and 11. repeated creation: rejection without
  -- duplicating contracts, items or audit rows.
  begin
    perform public.create_contract_from_sale(v_sale_legacy_null, v_contractor, null);
    raise exception 'Duplicate contract was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Contract already exists for this sale%' then raise; end if;
  end;
  begin
    perform public.create_contract_from_sale(v_sale_legacy_null, v_contractor, null);
    raise exception 'Repeated creation was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Contract already exists for this sale%' then raise; end if;
  end;
  if (select count(*) from public.contracts where sale_id = v_sale_legacy_null) <> 1
     or (select count(*) from public.contract_items where contract_id = v_contract_null) <> 1 then
    raise exception 'Repeated creation duplicated contract rows';
  end if;

  -- 12. Contractual read failure: unknown sale, no writes.
  begin
    perform public._build_contract_items_from_sale(gen_random_uuid());
    raise exception 'Unknown sale was accepted';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Sale not found%' then raise; end if;
  end;

  select count(*) into v_after_contracts from public.contracts;
  select count(*) into v_after_items from public.contract_items;
  select count(*) into v_after_audit from public.audit_logs;
  select count(*) into v_after_documents from public.contract_documents;
  select count(*) into v_after_enrollments from public.enrollments;
  select count(*) into v_after_sale_items from public.sale_items;
  select count(*) into v_after_sales from public.sales;

  -- 13. Related tables: five successful contracts/items/audits, no documents,
  -- no enrollments, no extra Sale Item, no extra Sale.
  if v_after_contracts <> v_before_contracts + 5
     or v_after_items <> v_before_items + 5
     or v_after_audit <> v_before_audit + 5
     or v_after_documents <> v_before_documents
     or v_after_enrollments <> v_before_enrollments
     or v_after_sale_items <> v_before_sale_items
     or v_after_sales <> v_before_sales then
    raise exception 'Unexpected persisted delta from the writer scenarios';
  end if;

  -- MULTIPLE defense-in-depth: a manually materialized multi-item contract
  -- cannot create a document or an enrollment.
  insert into public.contract_items(
    contract_id, position, sale_item_id, course_id, course_code_snapshot,
    course_name_snapshot, course_workload_snapshot, course_modality_snapshot, created_by
  ) values (
    v_contract_null, 2, null, v_course_second, v_second_code,
    'SMOKE 410 SECOND', 60, 'HIBRIDO', v_owner
  );
  if not public._contract_has_multiple_courses(v_contract_null) then
    raise exception 'Multi-course helper did not detect two items';
  end if;

  begin
    perform public.issue_contract(v_contract_null);
    raise exception 'Multi-item contract was issued';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Multi-course contracts require CONTRACT_PF_V2 approval%' then raise; end if;
  end;
  begin
    perform public.get_or_create_contract_document_draft(v_contract_null, 'CONTRACT', 'v1', '{}'::jsonb);
    raise exception 'Multi-item contract generated a document draft';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Multi-course contracts require CONTRACT_PF_V2 approval%' then raise; end if;
  end;
  begin
    perform public.create_contract_document_draft(v_contract_null, 'CONTRACT', 'v1', '{}'::jsonb);
    raise exception 'Multi-item contract created a document draft';
  exception when others then
    v_error := sqlerrm;
    if v_error not like '%Multi-course contracts require CONTRACT_PF_V2 approval%' then raise; end if;
  end;

  if (select status from public.contracts where id = v_contract_null) <> 'DRAFT'
     or (select count(*) from public.contract_documents) <> v_before_documents
     or (select count(*) from public.enrollments) <> v_before_enrollments then
    raise exception 'Multi-course gate produced unexpected side effects';
  end if;

  if pg_get_functiondef('public._create_enrollment_from_signed_contract(uuid)'::regprocedure)
       not like '%Multi-course contracts cannot create a singular enrollment%' then
    raise exception 'Enrollment multi-course gate is missing';
  end if;

  if has_function_privilege('authenticated', 'public._build_contract_items_from_sale(uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'public._build_contract_items_from_sale(uuid)', 'EXECUTE')
     or has_function_privilege('service_role', 'public._build_contract_items_from_sale(uuid)', 'EXECUTE') then
    raise exception 'Internal projection is executable by an API role';
  end if;

  perform set_config('request.jwt.claim.sub', null, true);
  perform set_config('request.jwt.claims', null, true);
  raise notice 'legacy contract compatibility smoke passed';
end;
$$;

rollback;
