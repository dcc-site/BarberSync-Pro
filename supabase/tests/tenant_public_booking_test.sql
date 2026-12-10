-- Tes booking publik per toko lewat header x-barbersync-toko (multi-tenant langkah 6). Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_a uuid := gen_random_uuid();
  o jsonb;
begin
  insert into tenants(id, slug, name) values ('TNT-PB', 'toko-pb', 'Toko PB'), ('TNT-PX', 'toko-mati', 'Toko Mati');
  update tenants set status = 'suspended' where id = 'TNT-PX';
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('BRC-PB', 'Cabang PB', '', '', true, 'TNT-PB');
  insert into auth.users(id, email) values (u_a, 'pba@t');
  insert into profiles(id, name, email, role, status) values (u_a, 'Owner A', 'pba@t', 'owner', 'active');
  perform set_config('request.jwt.claims', '', true);

  -- 1. tanpa header: toko utama, seperti link lama
  perform set_config('request.headers', '{"content-type": "application/json"}', true);
  if app_tenant_id() <> 'TNT-UTAMA' then raise exception 'TES GAGAL 1: tanpa header bukan toko utama'; end if;
  o := public_booking_options();
  if o::text like '%BRC-PB%' then raise exception 'TES GAGAL 1: link lama menampilkan cabang toko lain'; end if;
  perform set_config('request.headers', '', true);
  if app_tenant_id() <> 'TNT-UTAMA' then raise exception 'TES GAGAL 1: tanpa setting header bukan toko utama'; end if;

  -- 2. header slug toko PB (huruf besar & spasi diabaikan): hanya data toko PB
  perform set_config('request.headers', '{"x-barbersync-toko": " Toko-PB "}', true);
  if app_tenant_id() <> 'TNT-PB' then raise exception 'TES GAGAL 2: slug tidak dikenali'; end if;
  if not (public_tenant_info()->>'found')::boolean or public_tenant_info()->>'name' <> 'Toko PB' then
    raise exception 'TES GAGAL 2: info toko salah: %', public_tenant_info();
  end if;
  o := public_booking_options();
  if o::text not like '%BRC-PB%' or o::text like '%BRC-001%' then
    raise exception 'TES GAGAL 2: opsi booking toko PB salah';
  end if;
  -- data baru dari pengunjung masuk toko PB
  insert into customers(id, name, phone) values ('CUS-PB', 'Tamu PB', '628333');
  if (select tenant_id from customers where id = 'CUS-PB') <> 'TNT-PB' then
    raise exception 'TES GAGAL 2: data pengunjung tidak masuk toko PB';
  end if;

  -- 3. slug tidak dikenal / toko nonaktif: tidak ditemukan, tidak jatuh ke toko utama
  perform set_config('request.headers', '{"x-barbersync-toko": "tidak-ada"}', true);
  if app_tenant_id() is not null or (public_tenant_info()->>'found')::boolean then
    raise exception 'TES GAGAL 3: slug tidak dikenal dianggap ada';
  end if;
  o := public_booking_options();
  if o::text like '%BRC-001%' or o::text like '%BRC-PB%' then
    raise exception 'TES GAGAL 3: slug tidak dikenal menampilkan cabang';
  end if;
  begin
    insert into customers(id, name, phone) values ('CUS-PX', 'Tamu Nyasar', '628444');
    raise exception 'TES GAGAL 3: data tersimpan untuk slug tidak dikenal';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.headers', '{"x-barbersync-toko": "toko-mati"}', true);
  if app_tenant_id() is not null then raise exception 'TES GAGAL 3: toko nonaktif masih bisa dibooking'; end if;

  -- 4. user yang login tidak bisa pindah toko lewat header
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform set_config('request.headers', '{"x-barbersync-toko": "toko-pb"}', true);
  if app_tenant_id() <> 'TNT-UTAMA' then raise exception 'TES GAGAL 4: user login berpindah toko lewat header'; end if;
  if get_all_app_data()::text like '%BRC-PB%' then raise exception 'TES GAGAL 4: user login melihat data toko lain lewat header'; end if;

  -- 5. hak akses public_tenant_info
  if not has_function_privilege('anon', 'public_tenant_info()', 'execute') then
    raise exception 'TES GAGAL 5: pengunjung tidak bisa memanggil public_tenant_info';
  end if;
  if pg_get_userbyid((select proowner from pg_proc where oid = 'public_tenant_info()'::regprocedure)) <> 'barbersync_app' then
    raise exception 'TES GAGAL 5: public_tenant_info bukan milik barbersync_app';
  end if;

  perform set_config('request.headers', '', true);
  raise notice 'Tes booking publik per toko: SEMUA LULUS';
end $test$;
