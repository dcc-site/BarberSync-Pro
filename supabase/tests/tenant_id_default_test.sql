-- Tes nilai bawaan tenant_id dari user yang login (multi-tenant langkah 3). Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_a uuid := gen_random_uuid();   -- owner toko utama
  u_b uuid := gen_random_uuid();   -- owner tenant B
  u_x uuid := gen_random_uuid();   -- login tanpa profil
  t text;
begin
  insert into tenants(id, slug, name) values ('TNT-TB', 'toko-b', 'Toko B');
  insert into auth.users(id, email) values (u_a, 'ta@t'), (u_b, 'tb@t'), (u_x, 'tx@t');
  insert into profiles(id, name, email, role, status) values (u_a, 'Owner A', 'ta@t', 'owner', 'active');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_b, 'Owner B', 'tb@t', 'owner', 'active', 'TNT-TB');

  -- 1. semua 22 tabel memakai nilai bawaan dari login
  for t in select table_name from information_schema.columns
            where table_schema = 'public' and column_name = 'tenant_id' loop
    if (select column_default from information_schema.columns
         where table_schema = 'public' and table_name = t and column_name = 'tenant_id')
       not like '%current_tenant_id()%default_tenant_id()%' then
      raise exception 'TES GAGAL 1: nilai bawaan tenant_id di % tidak memakai login', t;
    end if;
  end loop;

  -- 2. tanpa login: masuk tenant default
  perform set_config('request.jwt.claims', '', true);
  if current_tenant_id() is not null then raise exception 'TES GAGAL 2: tenant ada tanpa login'; end if;
  insert into branches(id, name, address, phone, is_active) values ('BRC-D0', 'Tanpa login', '', '', true);
  if (select tenant_id from branches where id = 'BRC-D0') <> 'TNT-UTAMA' then
    raise exception 'TES GAGAL 2: data tanpa login tidak masuk tenant default';
  end if;

  -- 3. owner tenant B menyimpan cabang lewat fungsi aplikasi: masuk tenant B
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  if current_tenant_id() <> 'TNT-TB' then raise exception 'TES GAGAL 3: current_tenant_id salah untuk B'; end if;
  perform save_branch('{"name": "Cabang Toko B"}'::jsonb);
  if (select tenant_id from branches where name = 'Cabang Toko B') <> 'TNT-TB' then
    raise exception 'TES GAGAL 3: cabang dari owner B tidak masuk tenant B';
  end if;
  -- catatan aktivitas owner B juga masuk tenant B
  perform log_activity('TES_TENANT', 'catatan dari owner B');
  if (select tenant_id from activity_logs where user_id = u_b::text and action = 'TES_TENANT') <> 'TNT-TB' then
    raise exception 'TES GAGAL 3: catatan aktivitas owner B tidak masuk tenant B';
  end if;

  -- 4. owner toko utama: tetap masuk tenant utama
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform save_branch('{"name": "Cabang Toko A"}'::jsonb);
  if (select tenant_id from branches where name = 'Cabang Toko A') <> 'TNT-UTAMA' then
    raise exception 'TES GAGAL 4: cabang dari owner utama tidak masuk tenant utama';
  end if;

  -- 5. login tanpa profil: tenant default
  perform set_config('request.jwt.claims', json_build_object('sub', u_x)::text, true);
  if current_tenant_id() is not null then raise exception 'TES GAGAL 5: tenant ada tanpa profil'; end if;

  -- 6. browser tidak bisa memanggil fungsi tenant langsung
  if has_function_privilege('anon', 'current_tenant_id()', 'execute')
     or has_function_privilege('authenticated', 'current_tenant_id()', 'execute')
     or has_function_privilege('anon', 'default_tenant_id()', 'execute')
     or has_function_privilege('authenticated', 'default_tenant_id()', 'execute') then
    raise exception 'TES GAGAL 6: fungsi tenant bisa dipanggil browser';
  end if;

  raise notice 'Tes nilai bawaan tenant_id: SEMUA LULUS';
end $test$;
