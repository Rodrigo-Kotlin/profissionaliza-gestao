-- FASE 2.8A.6.4.8 — CONTRACT CREATION MULTI-ITEM
-- Local implementation only. The structural writer is prepared for N items,
-- while ONLINE_CATALOG and MULTIPLE contract creation remain backend-gated until
-- CONTRACT_PF_V2, legal approval and the N-enrollment design are approved.
begin;

-- -----------------------------------------------------------------------------
-- 1. Deterministic, server-owned Sale -> Contract Item projection.
--    The returned object contains:
--      projection: provenance plus the six academic snapshot fields
--      snapshot:   exactly the six fields accepted by the frozen validator
--    A zero-item sale is LEGACY and gets one synthetic item with null provenance.
--    No live catalog lookup is performed.
-- -----------------------------------------------------------------------------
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
    if v_sale.course_id is null
       or v_sale.course_name_snapshot is null
       or trim(v_sale.course_name_snapshot) = ''
       or v_sale.course_modality_snapshot is null
       or v_sale.course_modality_snapshot not in ('PRESENCIAL', 'ONLINE', 'HIBRIDO')
       or (v_sale.course_workload_snapshot is not null and v_sale.course_workload_snapshot <= 0) then
      raise exception 'Legacy sale academic snapshots are incomplete' using errcode = '22023';
    end if;

    v_projection := jsonb_build_array(jsonb_build_object(
      'position', 1,
      'sale_item_id', null,
      'course_id', v_sale.course_id::text,
      'course_code_snapshot', null,
      'course_name_snapshot', v_sale.course_name_snapshot,
      'course_workload_snapshot', v_sale.course_workload_snapshot,
      'course_modality_snapshot', v_sale.course_modality_snapshot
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

-- Shared defense-in-depth gate for document and enrollment RPCs. The writer
-- below rejects MULTIPLE/ONLINE_CATALOG before INSERT; this helper also protects
-- future or privileged paths that might materialize such a contract.
create or replace function public._contract_has_multiple_courses(p_contract_id uuid)
returns boolean
language sql
security definer
stable
set search_path = pg_catalog, public
set row_security = off
as $$
  select coalesce(jsonb_array_length(c.courses_snapshot) > 1, false)
      or exists (
        select 1
          from public.contract_items ci
         where ci.contract_id = c.id
         having count(*) > 1
      )
    from public.contracts c
   where c.id = p_contract_id;
$$;

revoke all on function public._contract_has_multiple_courses(uuid)
  from public, anon, authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 2. Contract writer. Public signature and return envelope are unchanged.
-- -----------------------------------------------------------------------------
create or replace function public.create_contract_from_sale(
  p_sale_id uuid,
  p_contractor_person_id uuid,
  p_contract_notes text default null
)
returns json
language plpgsql
security definer
volatile
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_sale record;
  v_student record;
  v_student_person record;
  v_contractor record;
  v_contract_id uuid;
  v_contract_code text;
  v_commercial boolean;
  v_projection jsonb;
  v_snapshot jsonb;
  v_item jsonb;
  v_item_count integer;
  v_course_name text;
  v_workload integer;
  v_modality text;
  v_contract_item_ids jsonb := '[]'::jsonb;
  v_course_ids jsonb;
  v_item_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if not public.has_permission('contracts.create') then
    raise exception 'Permission denied: contracts.create' using errcode = '42501';
  end if;

  select * into v_sale
    from public.sales
   where id = p_sale_id
   for update;
  if v_sale is null then
    raise exception 'Sale not found' using errcode = 'P0002';
  end if;
  if v_sale.status <> 'CONFIRMED' then
    raise exception 'Only confirmed sales can generate a contract' using errcode = '22023';
  end if;
  if v_sale.seller_user_id <> auth.uid()
     and not public.has_permission('contracts.view_all') then
    raise exception 'Permission denied: not sale seller' using errcode = '42501';
  end if;
  if exists (select 1 from public.contracts where sale_id = p_sale_id) then
    raise exception 'Contract already exists for this sale' using errcode = '22023';
  end if;

  v_commercial := v_sale.offer_id is not null;
  if v_commercial then
    if v_sale.course_id is null or v_sale.offer_id is null or v_sale.price_plan_id is null
       or v_sale.course_name_snapshot is null
       or v_sale.course_workload_snapshot is null
       or v_sale.course_modality_snapshot is null
       or v_sale.offer_code_snapshot is null
       or v_sale.offer_name_snapshot is null
       or v_sale.offer_type_snapshot is null
       or v_sale.price_plan_code_snapshot is null
       or v_sale.payment_method_snapshot is null
       or v_sale.pricing_model_snapshot is null
       or v_sale.total_amount_snapshot is null
       or v_sale.gross_value is null
       or v_sale.discount_value is null
       or v_sale.net_value is null then
      raise exception 'Commercial sale snapshots are incomplete' using errcode = '22023';
    end if;
    if v_sale.payment_method_snapshot <> 'CASH'
       and v_sale.pricing_model_snapshot <> 'CASH'
       and v_sale.installment_count_snapshot is null then
      raise exception 'Commercial installment count snapshot is required' using errcode = '22023';
    end if;
  end if;

  v_projection := public._build_contract_items_from_sale(p_sale_id);
  v_snapshot := v_projection -> 'snapshot';
  v_item_count := (v_projection ->> 'item_count')::integer;

  if v_sale.offer_type_snapshot = 'ONLINE_CATALOG' then
    raise exception 'ONLINE_CATALOG contract creation is not enabled' using errcode = '22023';
  end if;
  if v_item_count > 1 then
    raise exception 'Multi-course contract creation requires CONTRACT_PF_V2 approval' using errcode = '22023';
  end if;

  v_course_name := v_snapshot -> 0 ->> 'course_name_snapshot';
  v_modality := v_snapshot -> 0 ->> 'course_modality_snapshot';
  v_workload := (v_snapshot -> 0 ->> 'course_workload_snapshot')::integer;

  select * into v_student from public.students where id = v_sale.student_id;
  if v_student is null then
    raise exception 'Student not found' using errcode = 'P0002';
  end if;
  select * into v_student_person from public.people where id = v_student.person_id;
  if v_student_person is null then
    raise exception 'Student person not found' using errcode = 'P0002';
  end if;
  select * into v_contractor from public.people where id = p_contractor_person_id;
  if v_contractor is null then
    raise exception 'Contractor not found' using errcode = 'P0002';
  end if;

  v_contract_code := 'CTR-' || to_char(current_date, 'YYYY') || '-'
    || lpad(nextval('public.contract_code_seq')::text, 6, '0');

  insert into public.contracts (
    contract_code, sale_id, student_id, contractor_person_id, status,
    student_name_snapshot, contractor_name_snapshot, contractor_cpf_snapshot,
    contractor_address_snapshot, contractor_phone_snapshot, contractor_email_snapshot,
    course_name_snapshot, course_workload_snapshot, course_modality_snapshot,
    gross_value_snapshot, discount_value_snapshot, net_value_snapshot,
    payment_method_snapshot, installments_snapshot, commercial_notes_snapshot,
    offer_code_snapshot, offer_name_snapshot, offer_type_snapshot,
    price_plan_code_snapshot, commercial_payment_method_snapshot,
    pricing_model_snapshot, installment_count_commercial_snapshot,
    installment_amount_snapshot, cash_price_snapshot, enrollment_fee_snapshot,
    total_amount_snapshot, contract_notes, courses_snapshot, created_by, updated_by
  ) values (
    v_contract_code, p_sale_id, v_student.id, p_contractor_person_id, 'DRAFT',
    v_student_person.full_name, v_contractor.full_name, v_contractor.cpf,
    case
      when v_contractor.street is null
       and v_contractor.postal_code is null
       and v_contractor.city is null then null
      else jsonb_build_object(
        'postal_code', v_contractor.postal_code, 'street', v_contractor.street,
        'number', v_contractor.number, 'complement', v_contractor.complement,
        'district', v_contractor.district, 'city', v_contractor.city,
        'state', v_contractor.state, 'country', v_contractor.country
      )
    end,
    v_contractor.phone, v_contractor.email, v_course_name, v_workload, v_modality,
    v_sale.gross_value, v_sale.discount_value, v_sale.net_value,
    v_sale.payment_method, v_sale.installments, v_sale.commercial_notes,
    case when v_commercial then v_sale.offer_code_snapshot end,
    case when v_commercial then v_sale.offer_name_snapshot end,
    case when v_commercial then v_sale.offer_type_snapshot end,
    case when v_commercial then v_sale.price_plan_code_snapshot end,
    case when v_commercial then v_sale.payment_method_snapshot end,
    case when v_commercial then v_sale.pricing_model_snapshot end,
    case when v_commercial then v_sale.installment_count_snapshot end,
    case when v_commercial then v_sale.installment_amount_snapshot end,
    case when v_commercial then v_sale.cash_price_snapshot end,
    case when v_commercial then v_sale.enrollment_fee_snapshot end,
    case when v_commercial then v_sale.total_amount_snapshot end,
    nullif(trim(coalesce(p_contract_notes, '')), ''), v_snapshot, auth.uid(), auth.uid()
  ) returning id into v_contract_id;

  for v_item in select value from jsonb_array_elements(v_projection -> 'projection')
  loop
    insert into public.contract_items (
      contract_id, position, sale_item_id, course_id, course_code_snapshot,
      course_name_snapshot, course_workload_snapshot, course_modality_snapshot, created_by
    ) values (
      v_contract_id,
      (v_item ->> 'position')::integer,
      (v_item ->> 'sale_item_id')::uuid,
      (v_item ->> 'course_id')::uuid,
      v_item ->> 'course_code_snapshot',
      v_item ->> 'course_name_snapshot',
      (v_item ->> 'course_workload_snapshot')::integer,
      v_item ->> 'course_modality_snapshot',
      auth.uid()
    ) returning id into v_item_id;

    v_contract_item_ids := v_contract_item_ids || jsonb_build_array(v_item_id);
  end loop;

  select coalesce(jsonb_agg(item -> 'course_id' order by (item ->> 'position')::integer), '[]'::jsonb)
    into v_course_ids
    from jsonb_array_elements(v_snapshot) as elements(item);

  perform public.write_audit_log(
    'contracts.created', 'contract', v_contract_id::text,
    jsonb_build_object(
      'contract_code', v_contract_code,
      'sale_id', p_sale_id::text,
      'sale_code', v_sale.sale_code,
      'student_id', v_sale.student_id::text,
      'contractor_person_id', p_contractor_person_id::text,
      'course_id', v_sale.course_id::text,
      'course_ids', v_course_ids,
      'contract_item_ids', v_contract_item_ids,
      'item_count', v_item_count,
      'net_value_snapshot', v_sale.net_value,
      'status', 'DRAFT'
    )
  );

  return json_build_object(
    'contract_id', v_contract_id,
    'contract_code', v_contract_code,
    'status', 'DRAFT'
  );
end;
$$;

revoke execute on function public.create_contract_from_sale(uuid, uuid, text) from public, anon;
grant execute on function public.create_contract_from_sale(uuid, uuid, text) to authenticated;

-- -----------------------------------------------------------------------------
-- 3. Backend gates for scalar V1 document and enrollment paths.
-- -----------------------------------------------------------------------------
create or replace function public.issue_contract(p_contract_id uuid)
returns json
language plpgsql
security definer
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_contract record;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if not public.has_permission('contracts.issue') then
    raise exception 'Permission denied: contracts.issue' using errcode = '42501';
  end if;
  select * into v_contract from public.contracts where id = p_contract_id for update;
  if v_contract is null then
    raise exception 'Contract not found' using errcode = 'P0002';
  end if;
  if public._contract_has_multiple_courses(p_contract_id) then
    raise exception 'Multi-course contracts require CONTRACT_PF_V2 approval' using errcode = '22023';
  end if;
  if v_contract.status <> 'DRAFT' then
    raise exception 'Only draft contracts can be issued' using errcode = '22023';
  end if;
  update public.contracts
     set status = 'PENDING_SIGNATURE', issued_at = now(), updated_by = auth.uid()
   where id = p_contract_id;
  perform public.write_audit_log(
    'contracts.issued', 'contract', p_contract_id::text,
    jsonb_build_object('contract_code', v_contract.contract_code, 'sale_id', v_contract.sale_id::text)
  );
  return json_build_object('contract_id', p_contract_id, 'contract_code', v_contract.contract_code, 'status', 'PENDING_SIGNATURE');
end;
$$;

revoke execute on function public.issue_contract(uuid) from public, anon;
grant execute on function public.issue_contract(uuid) to authenticated;

create or replace function public._create_enrollment_from_signed_contract(p_contract_id uuid)
returns json
language plpgsql
security definer
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_contract record;
  v_sale record;
  v_enrollment record;
  v_student record;
  v_enrollment_id uuid;
  v_enrollment_code text;
begin
  select * into v_contract from public.contracts where id = p_contract_id for update;
  if v_contract is null then raise exception 'Contract not found' using errcode = 'P0002'; end if;
  if public._contract_has_multiple_courses(p_contract_id) then
    raise exception 'Multi-course contracts cannot create a singular enrollment' using errcode = '22023';
  end if;
  if v_contract.status <> 'SIGNED' then raise exception 'Only signed contracts can create an enrollment' using errcode = '22023'; end if;
  select * into v_sale from public.sales where id = v_contract.sale_id for update;
  if v_sale is null then raise exception 'Sale not found' using errcode = 'P0002'; end if;
  if v_sale.status <> 'CONFIRMED' then raise exception 'Only confirmed sales can create an enrollment' using errcode = '22023'; end if;
  select * into v_enrollment from public.enrollments where contract_id = v_contract.id;
  if found then
    return json_build_object('enrollment_id', v_enrollment.id, 'enrollment_code', v_enrollment.enrollment_code, 'status', v_enrollment.status, 'created', false);
  end if;
  if v_contract.student_id is distinct from v_sale.student_id then raise exception 'Contract student does not match sale student' using errcode = '22023'; end if;
  select * into v_student from public.students where id = v_sale.student_id;
  if v_student is null then raise exception 'Student not found' using errcode = 'P0002'; end if;
  v_enrollment_code := 'MAT-' || to_char(current_date, 'YYYY') || '-' || lpad(nextval('public.enrollment_code_seq')::text, 6, '0');
  insert into public.enrollments (
    enrollment_code, student_id, course_id, sale_id, contract_id, status, enrollment_date, created_by, updated_by
  ) values (
    v_enrollment_code, v_sale.student_id, v_sale.course_id, v_sale.id, v_contract.id, 'PENDING', now(), auth.uid(), null
  ) returning id into v_enrollment_id;
  perform public.write_audit_log(
    'enrollment.created', 'enrollment', v_enrollment_id::text,
    jsonb_build_object(
      'enrollment_id', v_enrollment_id::text, 'enrollment_code', v_enrollment_code,
      'student_id', v_sale.student_id::text, 'course_id', v_sale.course_id::text,
      'sale_id', v_sale.id::text, 'contract_id', v_contract.id::text,
      'old_status', null, 'new_status', 'PENDING'
    )
  );
  return json_build_object('enrollment_id', v_enrollment_id, 'enrollment_code', v_enrollment_code, 'status', 'PENDING', 'created', true);
end;
$$;

revoke all on function public._create_enrollment_from_signed_contract(uuid) from public, anon, authenticated;

-- The Edge Function checks status and existing FINAL documents before calling
-- this RPC; this SQL gate remains authoritative for draft creation.
create or replace function public.get_or_create_contract_document_draft(
  p_contract_id uuid,
  p_document_type text,
  p_template_version text,
  p_document_payload jsonb
)
returns json
language plpgsql
security definer
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_contract record;
  v_document record;
  v_version integer;
  v_document_id uuid;
  v_document_code text;
begin
  if auth.uid() is null or not public.has_permission('contracts.documents.generate') then
    raise exception 'Permission denied: contracts.documents.generate' using errcode = '42501';
  end if;
  select * into v_contract from public.contracts where id = p_contract_id for update;
  if v_contract is null then raise exception 'Contract not found' using errcode = 'P0002'; end if;
  if public._contract_has_multiple_courses(p_contract_id) then
    raise exception 'Multi-course contracts require CONTRACT_PF_V2 approval' using errcode = '22023';
  end if;
  if v_contract.status <> 'DRAFT' then raise exception 'Only draft contracts can generate documents' using errcode = '22023'; end if;
  if not public._can_access_contract_document(p_contract_id) then raise exception 'Not authorized to generate contract document' using errcode = '42501'; end if;
  if p_document_payload is null or jsonb_typeof(p_document_payload) <> 'object' then raise exception 'Document payload must be a JSON object' using errcode = '22023'; end if;
  if p_template_version is null or char_length(trim(p_template_version)) = 0 then raise exception 'Template version is required' using errcode = '22023'; end if;

  select * into v_document from public.contract_documents
   where contract_id = p_contract_id and status = 'FINAL'
   order by version desc limit 1;
  if found then
    return json_build_object(
      'document_id', v_document.id, 'contract_id', v_document.contract_id,
      'document_code', v_document.document_code, 'version', v_document.version,
      'status', v_document.status, 'template_version', v_document.template_version,
      'original_file_name', v_document.original_file_name, 'original_file_size', v_document.original_file_size,
      'original_sha256_prefix', left(v_document.original_sha256, 12),
      'generated_at', v_document.generated_at, 'issued_at', v_document.issued_at, 'idempotent', true
    );
  end if;

  select * into v_document from public.contract_documents
   where contract_id = p_contract_id and status = 'DRAFT'
   order by version desc limit 1;
  if found then
    update public.contract_documents set
      document_type = upper(trim(p_document_type)), template_version = trim(p_template_version),
      document_payload = p_document_payload, generated_by = auth.uid()
    where id = v_document.id;
    return json_build_object(
      'document_id', v_document.id, 'contract_id', v_document.contract_id,
      'document_code', v_document.document_code, 'version', v_document.version,
      'status', 'DRAFT', 'template_version', trim(p_template_version), 'idempotent', true
    );
  end if;

  select coalesce(max(version), 0) + 1 into v_version from public.contract_documents where contract_id = p_contract_id;
  v_document_code := replace(v_contract.contract_code, 'CTR-', 'DOC-CTR-') || '-V' || lpad(v_version::text, 2, '0');
  insert into public.contract_documents (
    contract_id, document_code, version, document_type, status, template_version, document_payload, generated_by
  ) values (
    p_contract_id, v_document_code, v_version, upper(trim(p_document_type)), 'DRAFT',
    trim(p_template_version), p_document_payload, auth.uid()
  ) returning id into v_document_id;
  perform public.write_audit_log(
    'contract.document_draft_created', 'contract_document', v_document_id::text,
    jsonb_build_object('contract_id', p_contract_id::text, 'document_code', v_document_code, 'version', v_version, 'status', 'DRAFT')
  );
  return json_build_object(
    'document_id', v_document_id, 'contract_id', p_contract_id,
    'document_code', v_document_code, 'version', v_version,
    'status', 'DRAFT', 'template_version', trim(p_template_version), 'idempotent', false
  );
end;
$$;

revoke execute on function public.get_or_create_contract_document_draft(uuid,text,text,jsonb) from public, anon;
grant execute on function public.get_or_create_contract_document_draft(uuid,text,text,jsonb) to authenticated;

create or replace function public.create_contract_document_draft(
  p_contract_id uuid,
  p_document_type text,
  p_template_version text,
  p_document_payload jsonb
)
returns json
language plpgsql
security definer
set search_path = pg_catalog, public
set row_security = off
as $$
declare
  v_contract record;
  v_version integer;
  v_document_id uuid;
  v_document_code text;
begin
  if auth.uid() is null or not public.has_permission('contracts.documents.generate') then
    raise exception 'Permission denied: contracts.documents.generate' using errcode = '42501';
  end if;
  select * into v_contract from public.contracts where id = p_contract_id for update;
  if v_contract is null then raise exception 'Contract not found' using errcode = 'P0002'; end if;
  if public._contract_has_multiple_courses(p_contract_id) then
    raise exception 'Multi-course contracts require CONTRACT_PF_V2 approval' using errcode = '22023';
  end if;
  if v_contract.status <> 'DRAFT' then raise exception 'Only draft contracts can create document drafts' using errcode = '22023'; end if;
  if not public._can_access_contract_document(p_contract_id) then raise exception 'Not authorized to create contract document' using errcode = '42501'; end if;
  if p_document_payload is null or jsonb_typeof(p_document_payload) <> 'object' then raise exception 'Document payload must be a JSON object' using errcode = '22023'; end if;
  if p_template_version is null or char_length(trim(p_template_version)) = 0 then raise exception 'Template version is required' using errcode = '22023'; end if;
  select coalesce(max(version), 0) + 1 into v_version from public.contract_documents where contract_id = p_contract_id;
  v_document_code := replace(v_contract.contract_code, 'CTR-', 'DOC-CTR-') || '-V' || lpad(v_version::text, 2, '0');
  insert into public.contract_documents (
    contract_id, document_code, version, document_type, status, template_version, document_payload, generated_by
  ) values (
    p_contract_id, v_document_code, v_version, upper(trim(p_document_type)), 'DRAFT',
    trim(p_template_version), p_document_payload, auth.uid()
  ) returning id into v_document_id;
  perform public.write_audit_log(
    'contract.document_draft_created', 'contract_document', v_document_id::text,
    jsonb_build_object('contract_id', p_contract_id::text, 'document_code', v_document_code, 'version', v_version, 'status', 'DRAFT')
  );
  return json_build_object(
    'document_id', v_document_id, 'contract_id', p_contract_id,
    'document_code', v_document_code, 'version', v_version, 'status', 'DRAFT'
  );
end;
$$;

revoke execute on function public.create_contract_document_draft(uuid,text,text,jsonb) from public, anon;
grant execute on function public.create_contract_document_draft(uuid,text,text,jsonb) to authenticated;

comment on function public._build_contract_items_from_sale(uuid) is
  'Internal deterministic Sale Item projection for the reviewed contract writer. No API execution.';
comment on function public.create_contract_from_sale(uuid,uuid,text) is
  'Creates one atomic DRAFT contract and its immutable item/snapshot projection. ONLINE_CATALOG and MULTIPLE remain backend-gated.';

commit;
