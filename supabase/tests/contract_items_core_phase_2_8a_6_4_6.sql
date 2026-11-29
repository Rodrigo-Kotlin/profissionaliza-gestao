-- FASE 2.8A.6.4.6 — CONTRACT ITEMS CORE SMOKE
-- Structural and read-RPC verification only. Every fixture, role assignment,
-- claim change and mutation is contained in this transaction and discarded by
-- the final ROLLBACK. No remote/persistent writes are performed.
begin;

do $$
declare
  v_view_perm uuid;
  v_view_all_perm uuid;
  v_temp_view_role uuid;
  v_temp_view_all_role uuid;
  v_owner_actor uuid;
  v_nonowner_actor uuid;
  v_no_perm_actor uuid;
  v_contract_id uuid;
  v_history_contract_id uuid;
  v_sale_id uuid;
  v_course_id uuid;
  v_course2_id uuid;
  v_sale_item_id uuid;
  v_sale_item2_id uuid;
  v_item1_id uuid;
  v_item2_id uuid;
  v_temp_user uuid;
  v_temp_course_id uuid;
  v_ref_item_id uuid;
  v_position integer;
  v_data json;
  v_error boolean;
  v_ok boolean;
  v_before_items integer;
  v_before_contracts integer;
  v_before_sales integer;
  v_before_enrollments integer;
  v_before_final_docs integer;
begin
  -- ---------------------------------------------------------------------------
  -- 0. Baseline: no historical backfill and no changes to adjacent domains.
  -- ---------------------------------------------------------------------------
  select count(*) into v_before_items from public.contract_items;
  select count(*) into v_before_contracts from public.contracts;
  select count(*) into v_before_sales from public.sales;
  select count(*) into v_before_enrollments from public.enrollments;
  select count(*) into v_before_final_docs from public.contract_documents where status = 'FINAL';

  if v_before_items <> 0 then
    raise exception 'Contract Items were backfilled';
  end if;

  -- ---------------------------------------------------------------------------
  -- 1. Permissions and temporary in-transaction roles (no persistent users).
  -- ---------------------------------------------------------------------------
  select id into v_view_perm from public.permissions where code = 'contracts.view';
  select id into v_view_all_perm from public.permissions where code = 'contracts.view_all';
  if v_view_perm is null or v_view_all_perm is null then
    raise exception 'Required contract permissions are missing';
  end if;

  insert into public.roles(code, name)
  values ('SMOKE_CI_VIEW', 'Smoke Contract Items View')
  returning id into v_temp_view_role;

  insert into public.roles(code, name)
  values ('SMOKE_CI_VIEW_ALL', 'Smoke Contract Items View All')
  returning id into v_temp_view_all_role;

  insert into public.role_permissions(role_id, permission_id)
  values (v_temp_view_role, v_view_perm);

  insert into public.role_permissions(role_id, permission_id)
  values
    (v_temp_view_all_role, v_view_perm),
    (v_temp_view_all_role, v_view_all_perm);

  select s.seller_user_id into v_owner_actor
  from public.contracts c
  join public.sales s on s.id = c.sale_id
  order by c.created_at
  limit 1;

  select u.id into v_nonowner_actor
  from auth.users u
  where not exists (
    select 1
    from public.contracts c
    join public.sales s on s.id = c.sale_id
    where s.seller_user_id = u.id
  )
  order by u.id
  limit 1;

  select u.id into v_no_perm_actor
  from auth.users u
  where u.id not in (v_owner_actor, v_nonowner_actor)
    and not exists (
      select 1
      from public.user_roles ur
      join public.role_permissions rp on rp.role_id = ur.role_id
      join public.permissions p on p.id = rp.permission_id
      where ur.user_id = u.id and p.code = 'contracts.view'
    )
  order by u.id
  limit 1;

  if v_owner_actor is null or v_nonowner_actor is null or v_no_perm_actor is null then
    raise exception 'Smoke actors could not be selected';
  end if;

  insert into public.user_roles(user_id, role_id)
  values
    (v_owner_actor, v_temp_view_role),
    (v_nonowner_actor, v_temp_view_role);

  -- ---------------------------------------------------------------------------
  -- 2. Table shape: no monetary, updated_at or updated_by columns.
  -- ---------------------------------------------------------------------------
  if (select count(*) from information_schema.columns
      where table_schema = 'public' and table_name = 'contract_items') <> 11 then
    raise exception 'Unexpected contract_items column count';
  end if;

  select bool_and(
    case column_name
      when 'id' then data_type = 'uuid' and is_nullable = 'NO' and column_default = 'gen_random_uuid()'
      when 'contract_id' then data_type = 'uuid' and is_nullable = 'NO'
      when 'position' then data_type = 'integer' and is_nullable = 'NO'
      when 'sale_item_id' then data_type = 'uuid' and is_nullable = 'YES'
      when 'course_id' then data_type = 'uuid' and is_nullable = 'NO'
      when 'course_code_snapshot' then data_type = 'text' and is_nullable = 'YES'
      when 'course_name_snapshot' then data_type = 'text' and is_nullable = 'NO'
      when 'course_workload_snapshot' then data_type = 'integer' and is_nullable = 'YES'
      when 'course_modality_snapshot' then data_type = 'text' and is_nullable = 'YES'
      when 'created_at' then data_type = 'timestamp with time zone' and is_nullable = 'NO' and column_default = 'now()'
      when 'created_by' then data_type = 'uuid' and is_nullable = 'YES'
      else false
    end
  )
  into v_ok
  from information_schema.columns
  where table_schema = 'public'
    and table_name = 'contract_items'
    and column_name in (
      'id','contract_id','position','sale_item_id','course_id',
      'course_code_snapshot','course_name_snapshot','course_workload_snapshot',
      'course_modality_snapshot','created_at','created_by'
    );

  if coalesce(v_ok, false) = false then
    raise exception 'contract_items column definition mismatch';
  end if;

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'contract_items'
      and (
        column_name in ('updated_at', 'updated_by')
        or column_name ~* '(price|amount|discount|total|fee)'
      )
  ) then
    raise exception 'Unsupported monetary or audit column found';
  end if;

  -- ---------------------------------------------------------------------------
  -- 3. PK, FKs, UNIQUEs, CHECKs and non-redundant indexes.
  -- ---------------------------------------------------------------------------
  if (select count(*) from pg_constraint
      where conrelid = 'public.contract_items'::regclass and contype = 'p') <> 1
     or not exists (
       select 1 from pg_constraint
       where conrelid = 'public.contract_items'::regclass
         and contype = 'p'
         and pg_get_constraintdef(oid) like '%(id)%'
     ) then
    raise exception 'contract_items primary key mismatch';
  end if;

  if (select count(*) from pg_constraint
      where conrelid = 'public.contract_items'::regclass
        and contype = 'f'
        and (
          (confrelid = 'public.contracts'::regclass and confdeltype = 'r')
          or (confrelid = 'public.sale_items'::regclass and confdeltype = 'r')
          or (confrelid = 'public.courses'::regclass and confdeltype = 'r')
          or (confrelid = 'auth.users'::regclass and confdeltype = 'n')
        )) <> 4 then
    raise exception 'contract_items foreign keys or delete rules mismatch';
  end if;

  if (select count(*) from pg_constraint
      where conrelid = 'public.contract_items'::regclass
        and contype = 'u'
        and conname in ('contract_items_contract_position_key','contract_items_contract_course_key')) <> 2 then
    raise exception 'contract_items uniqueness constraints mismatch';
  end if;

  if (select count(*) from pg_constraint
      where conrelid = 'public.contract_items'::regclass
        and contype = 'c'
        and conname in (
          'contract_items_position_check',
          'contract_items_name_not_blank_check',
          'contract_items_workload_check',
          'contract_items_modality_check'
        )) <> 4 then
    raise exception 'contract_items CHECK constraints mismatch';
  end if;

  if not exists (
    select 1 from pg_indexes
    where schemaname = 'public'
      and tablename = 'contract_items'
      and indexname = 'contract_items_sale_item_key'
      and indexdef ilike '%unique%'
      and indexdef ilike '%where (sale_item_id is not null)%'
  ) then
    raise exception 'Partial unique index on sale_item_id is missing';
  end if;

  if not exists (
    select 1 from pg_indexes
    where schemaname = 'public'
      and tablename = 'contract_items'
      and indexname = 'contract_items_course_id_idx'
  ) then
    raise exception 'course_id lookup index is missing';
  end if;

  if exists (
    select 1 from pg_indexes
    where schemaname = 'public'
      and tablename = 'contract_items'
      and indexdef ~ '\((contract_id)\)'
  ) then
    raise exception 'Redundant contract_id-only index found';
  end if;

  -- ---------------------------------------------------------------------------
  -- 4. RLS, zero policies and no direct API-role table grants.
  -- ---------------------------------------------------------------------------
  if not (select relrowsecurity from pg_class where oid = 'public.contract_items'::regclass) then
    raise exception 'Row Level Security is not enabled';
  end if;

  if (select count(*) from pg_policy where polrelid = 'public.contract_items'::regclass) <> 0 then
    raise exception 'Direct RLS policy found on contract_items';
  end if;

  if exists (
    select 1
    from pg_class c
    cross join lateral aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
    where c.oid = 'public.contract_items'::regclass
      and a.grantee in (
        0,
        (select oid from pg_roles where rolname = 'anon'),
        (select oid from pg_roles where rolname = 'authenticated')
      )
      and a.privilege_type in ('SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER')
  ) then
    raise exception 'Direct table grant found for PUBLIC/anon/authenticated';
  end if;

  if has_table_privilege('anon', 'public.contract_items', 'SELECT')
     or has_table_privilege('authenticated', 'public.contract_items', 'SELECT')
     or has_table_privilege('authenticated', 'public.contract_items', 'UPDATE') then
    raise exception 'API role has effective table privilege';
  end if;

  -- ---------------------------------------------------------------------------
  -- 5. Immutability trigger and function hardening.
  -- ---------------------------------------------------------------------------
  if (select count(*) from pg_trigger
      where tgrelid = 'public.contract_items'::regclass
        and tgname = 'contract_items_guard_mutation'
        and not tgisinternal
        and tgtype = 27) <> 1 then
    raise exception 'Immutability trigger mismatch';
  end if;

  if (select prosecdef from pg_proc
      where oid = 'public.guard_contract_item_mutation()'::regprocedure) = false then
    raise exception 'Guard function is not SECURITY DEFINER';
  end if;

  if exists (
    select 1
    from pg_proc p
    cross join lateral aclexplode(p.proacl) a
    where p.oid = 'public.guard_contract_item_mutation()'::regprocedure
      and a.grantee in (
        0,
        (select oid from pg_roles where rolname = 'anon'),
        (select oid from pg_roles where rolname = 'authenticated')
      )
      and a.privilege_type = 'EXECUTE'
  ) then
    raise exception 'Guard function is executable by an API role';
  end if;

  -- ---------------------------------------------------------------------------
  -- 6. RPC shape and hardening.
  -- ---------------------------------------------------------------------------
  if (select count(*) from pg_proc
      where pronamespace = 'public'::regnamespace and proname = 'list_contract_items') <> 1 then
    raise exception 'list_contract_items is overloaded or missing';
  end if;

  if not (select prosecdef from pg_proc where oid = 'public.list_contract_items(uuid)'::regprocedure) then
    raise exception 'list_contract_items is not SECURITY DEFINER';
  end if;
  if (select pg_get_function_result(oid) from pg_proc
      where oid = 'public.list_contract_items(uuid)'::regprocedure) <> 'json' then
    raise exception 'list_contract_items return type mismatch';
  end if;
  if not exists (
    select 1 from pg_proc p, unnest(p.proconfig) cfg
    where p.oid = 'public.list_contract_items(uuid)'::regprocedure
      and cfg like 'search_path=%pg_catalog%public%'
  ) then
    raise exception 'list_contract_items search_path is not hardened';
  end if;
  if not exists (
    select 1 from pg_proc p, unnest(p.proconfig) cfg
    where p.oid = 'public.list_contract_items(uuid)'::regprocedure
      and cfg = 'row_security=off'
  ) then
    raise exception 'list_contract_items row_security is not disabled in function';
  end if;

  if exists (
    select 1
    from pg_proc p
    cross join lateral aclexplode(p.proacl) a
    where p.oid = 'public.list_contract_items(uuid)'::regprocedure
      and a.grantee in (0, (select oid from pg_roles where rolname = 'anon'))
      and a.privilege_type = 'EXECUTE'
  ) then
    raise exception 'list_contract_items is executable by PUBLIC/anon';
  end if;

  if not has_function_privilege('authenticated', 'public.list_contract_items(uuid)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.list_contract_items(uuid)', 'EXECUTE') then
    raise exception 'list_contract_items execute grant mismatch';
  end if;

  -- ---------------------------------------------------------------------------
  -- 7. Fixtures inside the transaction.
  -- ---------------------------------------------------------------------------
  select c.id, c.sale_id, s.course_id
  into v_contract_id, v_sale_id, v_course_id
  from public.contracts c
  join public.sales s on s.id = c.sale_id
  where s.seller_user_id = v_owner_actor
  order by c.created_at
  limit 1;

  select c.id into v_history_contract_id
  from public.contracts c
  join public.sales s on s.id = c.sale_id
  where c.id <> v_contract_id
    and s.seller_user_id = v_owner_actor
    and not exists (
      select 1 from public.contract_items ci where ci.contract_id = c.id
    )
  order by c.created_at
  limit 1;

  select id into v_course2_id
  from public.courses
  where id <> v_course_id
  order by created_at
  limit 1;

  if v_contract_id is null or v_history_contract_id is null or v_course2_id is null then
    raise exception 'Smoke contracts/courses could not be selected';
  end if;

  select coalesce(max(position), 0) + 1 into v_position
  from public.sale_items
  where sale_id = v_sale_id;

  insert into public.sale_items(sale_id, position, course_id, course_name_snapshot, created_by)
  values (v_sale_id, v_position, v_course_id, 'SMOKE CI SALE ITEM 1', v_owner_actor)
  returning id into v_sale_item_id;

  insert into public.sale_items(sale_id, position, course_id, course_name_snapshot, created_by)
  values (v_sale_id, v_position + 1, v_course2_id, 'SMOKE CI SALE ITEM 2', v_owner_actor)
  returning id into v_sale_item2_id;

  -- Insert position 2 first to prove RPC ordering is explicit.
  insert into public.contract_items(
    contract_id, position, sale_item_id, course_id,
    course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  )
  values (
    v_contract_id, 2, null, v_course2_id,
    'SMK-CI-2', 'SMOKE CI ITEM 2', 120, 'ONLINE', v_owner_actor
  )
  returning id into v_item2_id;

  insert into public.contract_items(
    contract_id, position, sale_item_id, course_id,
    course_code_snapshot, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  )
  values (
    v_contract_id, 1, v_sale_item_id, v_course_id,
    'SMK-CI-1', 'SMOKE CI ITEM 1', 100, 'PRESENCIAL', v_owner_actor
  )
  returning id into v_item1_id;

  if v_item1_id is null or v_item2_id is null or v_sale_item_id is null or v_sale_item2_id is null then
    raise exception 'Smoke fixtures were not created';
  end if;

  -- ---------------------------------------------------------------------------
  -- 8. Constraint negative scenarios.
  -- ---------------------------------------------------------------------------
  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot)
    values (v_contract_id, 1, v_course2_id, 'DUPLICATE POSITION');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Duplicate position was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot)
    values (v_contract_id, 3, v_course_id, 'DUPLICATE COURSE');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Duplicate course was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, sale_item_id, course_id, course_name_snapshot)
    values (v_contract_id, 4, v_sale_item_id, v_course2_id, 'DUPLICATE SALE ITEM');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Duplicate Sale Item was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot)
    values (v_contract_id, 0, v_course2_id, 'INVALID POSITION');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Position zero was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot)
    values (v_contract_id, 5, v_course2_id, '   ');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Blank snapshot name was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot, course_workload_snapshot)
    values (v_contract_id, 5, v_course2_id, 'INVALID WORKLOAD', 0);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Zero workload was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot, course_modality_snapshot)
    values (v_contract_id, 5, v_course2_id, 'EAD NOT CONVERTED', 'EAD');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'EAD modality was silently converted or accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot, course_modality_snapshot)
    values (v_contract_id, 5, v_course2_id, 'OUTRO NOT CONVERTED', 'OUTRO');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'OUTRO modality was silently converted or accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot)
    values ('00000000-0000-0000-0000-000000000000', 5, v_course2_id, 'INVALID CONTRACT');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Invalid contract_id was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, sale_item_id, course_id, course_name_snapshot)
    values (v_contract_id, 5, '00000000-0000-0000-0000-000000000000', v_course2_id, 'INVALID SALE ITEM');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Invalid sale_item_id was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot)
    values (v_contract_id, 5, '00000000-0000-0000-0000-000000000000', 'INVALID COURSE');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Invalid course_id was accepted'; end if;

  v_error := false;
  begin
    insert into public.contract_items(contract_id, position, course_id, course_name_snapshot, created_by)
    values (v_contract_id, 5, v_course2_id, 'INVALID CREATOR', '00000000-0000-0000-0000-000000000000');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Invalid created_by was accepted'; end if;

  -- NULL provenance remains valid for historical contracts.
  if (select count(*) from public.contract_items
      where contract_id = v_contract_id and sale_item_id is null) <> 1 then
    raise exception 'NULL sale_item_id was not accepted';
  end if;

  -- ---------------------------------------------------------------------------
  -- 9. Immutability and RESTRICT behavior.
  -- ---------------------------------------------------------------------------
  v_error := false;
  begin
    update public.contract_items set position = 9 where id = v_item1_id;
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Contract Item UPDATE was accepted'; end if;

  v_error := false;
  begin
    delete from public.contract_items where id = v_item1_id;
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Contract Item DELETE was accepted'; end if;

  v_error := false;
  begin
    delete from public.contracts where id = v_contract_id;
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Referenced Contract deletion was accepted'; end if;

  v_error := false;
  begin
    delete from public.sale_items where id = v_sale_item_id;
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Referenced Sale Item deletion was accepted'; end if;

  v_error := false;
  begin
    delete from public.courses where id = v_course2_id;
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Referenced Course deletion was accepted'; end if;

  -- created_by -> auth.users ON DELETE SET NULL is implemented by PostgreSQL as
  -- an UPDATE. The immutability guard must tolerate only that referential
  -- change and must still reject any direct business UPDATE.
  insert into auth.users(id, email)
  values (gen_random_uuid(), 'smoke-ci-' || gen_random_uuid() || '@local.invalid')
  returning id into v_temp_user;

  insert into public.courses(code, name, modality, workload_hours, status)
  values ('SMK-CI-REF', 'SMOKE CI REF COURSE', 'ONLINE', 80, 'DRAFT')
  returning id into v_temp_course_id;

  insert into public.contract_items(
    contract_id, position, course_id, course_name_snapshot,
    course_workload_snapshot, course_modality_snapshot, created_by
  )
  values (
    v_contract_id, 6, v_temp_course_id, 'SMOKE CI REF ITEM',
    80, 'ONLINE', v_temp_user
  )
  returning id into v_ref_item_id;

  if v_temp_user is null or v_temp_course_id is null or v_ref_item_id is null then
    raise exception 'created_by referential fixture was not created';
  end if;

  v_error := false;
  begin
    update public.contract_items
    set created_by = null, position = 7
    where id = v_ref_item_id;
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Direct UPDATE disguised as SET NULL was accepted'; end if;

  delete from auth.users where id = v_temp_user;

  if (select created_by from public.contract_items where id = v_ref_item_id) is not null then
    raise exception 'ON DELETE SET NULL was blocked by immutability trigger';
  end if;
  if (select position from public.contract_items where id = v_ref_item_id) <> 6
     or (select course_name_snapshot from public.contract_items where id = v_ref_item_id) <> 'SMOKE CI REF ITEM' then
    raise exception 'Referential SET NULL changed immutable business fields';
  end if;

  -- Snapshots are independent from catalog mutations.
  update public.courses
  set name = 'SMOKE CI MUTATED COURSE',
      workload_hours = 999,
      modality = 'HIBRIDO'
  where id in (v_course_id, v_course2_id);

  if (select course_name_snapshot from public.contract_items where id = v_item1_id) <> 'SMOKE CI ITEM 1'
     or (select course_workload_snapshot from public.contract_items where id = v_item1_id) <> 100
     or (select course_modality_snapshot from public.contract_items where id = v_item1_id) <> 'PRESENCIAL'
     or (select course_name_snapshot from public.contract_items where id = v_item2_id) <> 'SMOKE CI ITEM 2'
     or (select course_workload_snapshot from public.contract_items where id = v_item2_id) <> 120
     or (select course_modality_snapshot from public.contract_items where id = v_item2_id) <> 'ONLINE' then
    raise exception 'Catalog mutation changed Contract Item snapshots';
  end if;

  -- ---------------------------------------------------------------------------
  -- 10. RPC: authentication, RBAC, ownership, ordering and historical contract.
  -- ---------------------------------------------------------------------------
  perform set_config('request.jwt.claim.sub', NULL, true);
  perform set_config('request.jwt.claims', NULL, true);
  v_error := false;
  begin
    perform public.list_contract_items(v_contract_id);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Anonymous RPC read was accepted'; end if;

  -- No permission.
  perform set_config('request.jwt.claim.sub', v_no_perm_actor::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_no_perm_actor::text, 'role', 'authenticated')::text, true);
  v_error := false;
  begin
    perform public.list_contract_items(v_contract_id);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Actor without contracts.view was accepted'; end if;

  -- Owner with contracts.view only.
  perform set_config('request.jwt.claim.sub', v_owner_actor::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner_actor::text, 'role', 'authenticated')::text, true);
  v_data := public.list_contract_items(v_contract_id);
  -- Three items are present here: the two ordered snapshots plus the
  -- referential fixture that remains after its creator is deleted.
  if v_data is null or json_array_length(v_data) <> 3 then
    raise exception 'Owner RPC did not return three Contract Items';
  end if;
  if (v_data->0->>'position')::integer <> 1 or (v_data->1->>'position')::integer <> 2 then
    raise exception 'RPC items were not ordered by position';
  end if;
  if (v_data->0->>'course_name_snapshot') <> 'SMOKE CI ITEM 1'
     or (v_data->1->>'course_name_snapshot') <> 'SMOKE CI ITEM 2' then
    raise exception 'RPC did not preserve snapshots';
  end if;
  if (v_data->0->>'sale_item_id')::uuid <> v_sale_item_id then
    raise exception 'RPC did not expose Sale Item provenance';
  end if;
  if (v_data::jsonb -> 0) ? 'created_by'
     or (v_data::jsonb -> 0) ? 'updated_at'
     or (v_data::jsonb -> 0) ? 'updated_by' then
    raise exception 'RPC exposed non-authorized columns';
  end if;
  if exists (
    select 1 from jsonb_object_keys(v_data::jsonb -> 0) k
    where k ~* '(price|amount|discount|total|fee)'
  ) then
    raise exception 'RPC exposed monetary columns';
  end if;

  v_data := public.list_contract_items(v_history_contract_id);
  if v_data is null or json_array_length(v_data) <> 0 then
    raise exception 'Historical contract did not return []';
  end if;

  v_error := false;
  begin
    perform public.list_contract_items('00000000-0000-0000-0000-000000000000');
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Missing contract lookup did not fail safely'; end if;

  v_error := false;
  begin
    perform public.list_contract_items(null);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'NULL p_contract_id was accepted'; end if;

  -- View-only non-owner is rejected.
  perform set_config('request.jwt.claim.sub', v_nonowner_actor::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_nonowner_actor::text, 'role', 'authenticated')::text, true);
  v_error := false;
  begin
    perform public.list_contract_items(v_contract_id);
  exception when others then v_error := true;
  end;
  if not v_error then raise exception 'Non-owner without view_all was accepted'; end if;

  -- Same non-owner with contracts.view_all is accepted.
  insert into public.user_roles(user_id, role_id)
  values (v_nonowner_actor, v_temp_view_all_role);

  v_data := public.list_contract_items(v_contract_id);
  if v_data is null or json_array_length(v_data) <> 3 then
    raise exception 'contracts.view_all did not authorize the read';
  end if;

  v_data := public.list_contract_items(v_history_contract_id);
  if v_data is null or json_array_length(v_data) <> 0 then
    raise exception 'Historical contract view_all read did not return []';
  end if;

  -- Clear claims again before rollback.
  perform set_config('request.jwt.claim.sub', NULL, true);
  perform set_config('request.jwt.claims', NULL, true);

  -- ---------------------------------------------------------------------------
  -- 11. Adjacent domains remain unchanged.
  -- ---------------------------------------------------------------------------
  if (select count(*) from public.contracts) <> v_before_contracts
     or (select count(*) from public.sales) <> v_before_sales
     or (select count(*) from public.enrollments) <> v_before_enrollments
     or (select count(*) from public.contract_documents where status = 'FINAL') <> v_before_final_docs then
    raise exception 'Adjacent domain count changed';
  end if;

  raise notice 'contract_items core smoke passed';
end;
$$;

rollback;
