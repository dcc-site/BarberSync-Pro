-- Tes isolasi data antar tenant (multi-tenant langkah 5). Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_ob uuid := gen_random_uuid();   -- owner tenant B
  u_oa uuid := gen_random_uuid();   -- owner toko utama
  d jsonb; k text; el jsonb; n int; v_cust text; v_branch_name text; v_rows_a int; v_seen_a int;
  v_leaks text := '';
begin
  -- 0. pengaman: semua fungsi aplikasi dimiliki barbersync_app, kecuali 3 penentu tenant
  --    dan fungsi platform_* (khusus edge function platform-tenants)
  select string_agg(p.proname, ', ') into k from pg_proc p
   where p.pronamespace = 'public'::regnamespace
     and pg_get_userbyid(p.proowner) <> 'barbersync_app'
     and p.proname not in ('current_tenant_id', 'default_tenant_id', 'app_tenant_id')
     and p.proname not like 'platform\_%';
  if k is not null then
    raise exception 'TES GAGAL 0: fungsi bukan milik barbersync_app (tambahkan "alter function ... owner to barbersync_app"): %', k;
  end if;
  -- fungsi platform_* melewati RLS: tidak boleh bisa dipanggil pengguna aplikasi
  select string_agg(p.proname, ', ') into k from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.proname like 'platform\_%'
     and (has_function_privilege('anon', p.oid, 'execute')
          or has_function_privilege('authenticated', p.oid, 'execute')
          or has_function_privilege('barbersync_app', p.oid, 'execute'));
  if k is not null then
    raise exception 'TES GAGAL 0: fungsi platform bisa dipanggil pengguna aplikasi: %', k;
  end if;
  if (select rolbypassrls or rolsuper from pg_roles where rolname = 'barbersync_app') then
    raise exception 'TES GAGAL 0: barbersync_app melewati RLS';
  end if;
  select string_agg(c.relname, ', ') into k from pg_class c
   where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
     and exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = c.relname and column_name = 'tenant_id')
     and not exists (select 1 from pg_policies where schemaname = 'public' and tablename = c.relname
                     and policyname = 'tenant_isolation' and 'barbersync_app' = any(roles));
  if k is not null then raise exception 'TES GAGAL 0: tabel tanpa policy tenant_isolation: %', k; end if;

  -- data tenant B
  -- paket Bisnis (beberapa cabang) agar uji pembajakan cabang di bawah tidak terhenti oleh batas cabang paket
  insert into tenants(id, slug, name, plan) values ('TNT-IB', 'isolasi-b', 'Isolasi B', 'bisnis');
  insert into auth.users(id, email) values (u_ob, 'iob@t'), (u_oa, 'ioa@t');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_ob, 'Owner B', 'iob@t', 'owner', 'active', 'TNT-IB');
  insert into profiles(id, name, email, role, status) values (u_oa, 'Owner A', 'ioa@t', 'owner', 'active');
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('BRC-IB', 'Cabang B', '', '', true, 'TNT-IB');
  insert into customers(id, name, phone, tenant_id) values ('CUS-IB', 'Pelanggan B', '628111', 'TNT-IB');
  select id into v_cust from customers where tenant_id = 'TNT-UTAMA' limit 1;
  if v_cust is null then
    insert into customers(id, name, phone) values ('CUS-IA', 'Pelanggan A', '628222') returning id into v_cust;
  end if;
  select count(*) into v_rows_a from branches where tenant_id = 'TNT-UTAMA';

  -- 1. owner B memuat data aplikasi: tidak ada satu baris pun milik tenant lain
  perform set_config('request.jwt.claims', json_build_object('sub', u_ob)::text, true);
  d := get_all_app_data();
  for k in select jsonb_object_keys(d) loop
    if jsonb_typeof(d->k) = 'array' then
      for el in select jsonb_array_elements(d->k) loop
        if jsonb_typeof(el) = 'object' and el ? 'tenant_id' and el->>'tenant_id' <> 'TNT-IB' then
          v_leaks := v_leaks || k || ':' || coalesce(el->>'id', '?') || ' ';
        end if;
      end loop;
    end if;
  end loop;
  if v_leaks <> '' then raise exception 'TES GAGAL 1: data tenant lain terlihat oleh owner B: %', v_leaks; end if;
  if jsonb_array_length(d->'branches') <> 1 or jsonb_array_length(d->'customers') <> 1 then
    raise exception 'TES GAGAL 1: owner B tidak melihat datanya sendiri (cabang %, pelanggan %)',
      jsonb_array_length(d->'branches'), jsonb_array_length(d->'customers');
  end if;
  if jsonb_array_length(d->'users') <> 1 then
    raise exception 'TES GAGAL 1: daftar user owner B berisi % orang', jsonb_array_length(d->'users');
  end if;

  -- 2. owner B tidak bisa mengubah atau menghapus data toko utama walau tahu ID-nya
  select name into v_branch_name from branches where id = 'BRC-001';
  perform save_branch('{"id": "BRC-001", "name": "Dibajak"}'::jsonb);
  if (select name from branches where id = 'BRC-001') <> v_branch_name then
    raise exception 'TES GAGAL 2: owner B mengubah cabang toko utama';
  end if;
  begin
    perform delete_customer(v_cust);
  exception when others then null;
  end;
  if not exists (select 1 from customers where id = v_cust) then
    raise exception 'TES GAGAL 2: owner B menghapus pelanggan toko utama';
  end if;

  -- 3. owner toko utama tetap melihat semua datanya, dan tidak melihat data B
  perform set_config('request.jwt.claims', json_build_object('sub', u_oa)::text, true);
  d := get_all_app_data();
  select count(*) into v_seen_a from jsonb_array_elements(d->'branches') x(br) where x.br->>'tenant_id' = 'TNT-UTAMA';
  if v_seen_a <> v_rows_a then
    raise exception 'TES GAGAL 3: owner utama melihat % dari % cabangnya', v_seen_a, v_rows_a;
  end if;
  if d::text like '%CUS-IB%' or d::text like '%BRC-IB%' then
    raise exception 'TES GAGAL 3: owner utama melihat data tenant B';
  end if;

  -- 4. booking publik (tanpa login) hanya melihat toko utama
  perform set_config('request.jwt.claims', '', true);
  if public_booking_options()::text like '%BRC-IB%' then
    raise exception 'TES GAGAL 4: booking publik menampilkan cabang tenant B';
  end if;

  -- 5. tenant nonaktif ditolak
  update tenants set status = 'suspended' where id = 'TNT-IB';
  perform set_config('request.jwt.claims', json_build_object('sub', u_ob)::text, true);
  begin
    perform get_all_app_data();
    raise exception 'TES GAGAL 5: user tenant nonaktif masih bisa memuat data';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Akses toko ini sedang dinonaktifkan%' then raise exception 'TES GAGAL 5: pesan tak terduga: %', sqlerrm; end if;
  end;

  raise notice 'Tes isolasi antar tenant: SEMUA LULUS';
end $test$;
