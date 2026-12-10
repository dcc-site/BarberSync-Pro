-- Tes pendaftaran toko baru (platform_create_tenant dan kawan-kawan). Dijalankan otomatis oleh
-- supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_new uuid := gen_random_uuid();   -- owner toko baru
  u_two uuid := gen_random_uuid();   -- akun kedua (untuk uji gagal)
  u_main uuid := gen_random_uuid();  -- owner toko utama
  r jsonb; d jsonb; v_tenant text; v_branch text; err text;
  v_main_branches int; v_tenants int; n int;
begin
  insert into auth.users(id, email) values (u_new, 'baru@t'), (u_two, 'dua@t'), (u_main, 'utama@t');
  insert into profiles(id, name, email, role, status) values (u_main, 'Owner Utama', 'utama@t', 'owner', 'active');
  select count(*) into v_main_branches from branches where tenant_id = 'TNT-UTAMA';

  -- 1. buat toko baru beserta isi awalnya
  r := platform_create_tenant(jsonb_build_object('slug', ' Toko-Baru ', 'name', 'Toko Baru', 'owner_id', u_new,
         'owner_name', 'Budi Baru', 'owner_email', 'BARU@t', 'phone', '0811', 'address', 'Jl. Baru 1'));
  v_tenant := r->>'tenant_id'; v_branch := r->>'branch_id';
  if not (r->>'success')::boolean or r->>'slug' <> 'toko-baru' then raise exception 'TES GAGAL 1: hasil %', r; end if;
  if not exists (select 1 from tenants where id = v_tenant and slug = 'toko-baru' and name = 'Toko Baru'
                 and status = 'active' and not is_default) then
    raise exception 'TES GAGAL 1: baris tenant salah';
  end if;
  if (select count(*) from shop_settings where tenant_id = v_tenant) <> 11
     or (select value from shop_settings where tenant_id = v_tenant and key = 'shop_name') <> 'Toko Baru'
     or (select count(*) from permissions where tenant_id = v_tenant) <> 4
     or (select count(*) from branches where tenant_id = v_tenant and id = v_branch and name = 'Cabang Utama') <> 1
     or not exists (select 1 from profiles where id = u_new and tenant_id = v_tenant and role = 'owner'
                    and status = 'active' and email = 'baru@t') then
    raise exception 'TES GAGAL 1: isi awal toko baru tidak lengkap';
  end if;
  if (select count(*) from branches where tenant_id = 'TNT-UTAMA') <> v_main_branches then
    raise exception 'TES GAGAL 1: data toko utama berubah';
  end if;

  -- 2. owner toko baru bisa login dan hanya melihat tokonya sendiri
  perform set_config('request.jwt.claims', json_build_object('sub', u_new)::text, true);
  d := get_my_profile();
  if d->'profile'->>'role' is distinct from 'owner' and d->>'role' is distinct from 'owner' then
    raise exception 'TES GAGAL 2: profil owner baru %', left(d::text, 200);
  end if;
  d := get_all_app_data();
  if jsonb_array_length(d->'branches') <> 1 or d->'branches'->0->>'id' <> v_branch
     or jsonb_array_length(d->'services') <> 0 or jsonb_array_length(d->'customers') <> 0 then
    raise exception 'TES GAGAL 2: data aplikasi toko baru salah';
  end if;
  if d->'settings'->>'shop_name' is distinct from 'Toko Baru' then
    raise exception 'TES GAGAL 2: nama toko di aplikasi %', d->'settings'->>'shop_name';
  end if;
  perform save_service('{"name":"Potong Baru","category":"Haircut","duration_minutes":30,"price":50000,"is_active":true}'::jsonb);
  if (select count(*) from services where tenant_id = v_tenant) <> 1 then
    raise exception 'TES GAGAL 2: layanan baru tidak masuk toko baru';
  end if;

  -- 3. booking publik dengan slug toko baru
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.headers', '{"x-barbersync-toko":"toko-baru"}', true);
  if public_tenant_info()->>'name' <> 'Toko Baru'
     or jsonb_array_length(public_booking_options()->'branches') <> 1 then
    raise exception 'TES GAGAL 3: booking publik toko baru salah';
  end if;
  perform set_config('request.headers', '{}', true);

  -- 4. input salah ditolak dan tidak meninggalkan data
  select count(*) into v_tenants from tenants;
  foreach d in array array[
    jsonb_build_object('slug', 'toko-baru', 'name', 'X', 'owner_id', u_two, 'owner_name', 'Dua', 'owner_email', 'dua@t'),
    jsonb_build_object('slug', 'admin', 'name', 'X', 'owner_id', u_two, 'owner_name', 'Dua', 'owner_email', 'dua@t'),
    jsonb_build_object('slug', 'Toko Spasi', 'name', 'X', 'owner_id', u_two, 'owner_name', 'Dua', 'owner_email', 'dua@t'),
    jsonb_build_object('slug', 'ab', 'name', 'X', 'owner_id', u_two, 'owner_name', 'Dua', 'owner_email', 'dua@t'),
    jsonb_build_object('slug', 'toko-dua', 'name', '', 'owner_id', u_two, 'owner_name', 'Dua', 'owner_email', 'dua@t'),
    jsonb_build_object('slug', 'toko-dua', 'name', 'X', 'owner_id', u_main, 'owner_name', 'Dua', 'owner_email', 'dua@t'),
    jsonb_build_object('slug', 'toko-dua', 'name', 'X', 'owner_id', gen_random_uuid(), 'owner_name', 'Dua', 'owner_email', 'dua@t'),
    jsonb_build_object('slug', 'toko-dua', 'name', 'X', 'owner_id', u_two, 'owner_name', '', 'owner_email', 'dua@t')
  ] loop
    err := null;
    begin
      perform platform_create_tenant(d);
    exception when others then err := sqlerrm;
    end;
    if err is null then raise exception 'TES GAGAL 4: input salah diterima: %', d; end if;
  end loop;
  if (select count(*) from tenants) <> v_tenants or exists (select 1 from profiles where id = u_two) then
    raise exception 'TES GAGAL 4: input salah meninggalkan data';
  end if;

  -- 5. nonaktifkan / aktifkan
  perform platform_set_tenant_status(v_tenant, 'suspended');
  perform set_config('request.jwt.claims', json_build_object('sub', u_new)::text, true);
  err := null;
  begin perform get_all_app_data(); exception when others then err := sqlerrm; end;
  if err is distinct from 'Akses toko ini sedang dinonaktifkan. Hubungi pengelola BarberSync.' then
    raise exception 'TES GAGAL 5: toko nonaktif masih bisa dibuka (%)', err;
  end if;
  perform set_config('request.jwt.claims', '', true);
  perform platform_set_tenant_status(v_tenant, 'active');
  perform set_config('request.jwt.claims', json_build_object('sub', u_new)::text, true);
  perform get_all_app_data();
  perform set_config('request.jwt.claims', '', true);
  err := null;
  begin perform platform_set_tenant_status('TNT-UTAMA', 'suspended'); exception when others then err := sqlerrm; end;
  if err is null or (select status from tenants where id = 'TNT-UTAMA') <> 'active' then
    raise exception 'TES GAGAL 5: toko utama bisa dinonaktifkan';
  end if;

  -- 6. daftar toko
  d := platform_list_tenants();
  select count(*) into n from jsonb_array_elements(d) e
   where e->>'id' = v_tenant and (e->>'branches')::int = 1 and (e->>'staff')::int = 1
     and e->'owners'->0->>'email' = 'baru@t';
  if n <> 1 or d->0->>'id' <> 'TNT-UTAMA' then raise exception 'TES GAGAL 6: daftar toko %', left(d::text, 300); end if;

  -- 7. pengguna aplikasi tidak bisa memanggil fungsi platform
  foreach err in array array['anon', 'authenticated'] loop
    execute format('set local role %I', err);
    begin
      perform platform_list_tenants();
      raise exception 'TES GAGAL 7: % bisa memanggil platform_list_tenants', err;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  if has_table_privilege('authenticated', 'platform_admins', 'select')
     or has_table_privilege('anon', 'platform_admins', 'select') then
    raise exception 'TES GAGAL 7: platform_admins terbaca pengguna aplikasi';
  end if;

  raise notice 'Tes pendaftaran toko baru: SEMUA LULUS';
end $test$;
