-- Tes kunci unik per tenant (multi-tenant langkah 4). Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_oa uuid := gen_random_uuid(); u_ob uuid := gen_random_uuid();  -- owner toko utama / tenant B
  u_ba uuid := gen_random_uuid(); u_bb uuid := gen_random_uuid();  -- barber toko utama / tenant B
  v_items text := '[{"item_type":"service","item_id":"%s","item_name":"Haircut","barber_id":"%s","qty":1,"unit_price":65000}]';
  v_today text := to_char(now() at time zone 'Asia/Jakarta', 'YYYYMMDD');
  v_perm_a int; v_inv_a1 text; v_inv_a2 text; v_inv_b1 text;
begin
  -- paket Bisnis: tes di bawah menyimpan hak akses per jabatan (fitur paket Bisnis)
  insert into tenants(id, slug, name, plan) values ('TNT-KB', 'kunci-b', 'Kunci B', 'bisnis');
  insert into auth.users(id, email) values (u_oa, 'koa@t'), (u_ob, 'kob@t'), (u_ba, 'kba@t'), (u_bb, 'kbb@t');
  insert into profiles(id, name, email, role, status) values
    (u_oa, 'Owner A', 'koa@t', 'owner', 'active'), (u_ba, 'Barber A', 'kba@t', 'barber', 'active');
  insert into profiles(id, name, email, role, status, tenant_id) values
    (u_ob, 'Owner B', 'kob@t', 'owner', 'active', 'TNT-KB'), (u_bb, 'Barber B', 'kbb@t', 'barber', 'active', 'TNT-KB');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('KB-A', u_ba, 'Barber A', 'percent', 40, 'available', 'barber', 'BRC-001');
  -- tenant B punya cabang & layanan sendiri (data toko utama tidak terlihat olehnya)
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('BRC-KB', 'Cabang B', '', '', true, 'TNT-KB');
  insert into services(id, name, category, duration_minutes, price, is_active, tenant_id) values
    ('SRV-KB', 'Haircut B', 'Haircut', 45, 65000, true, 'TNT-KB');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id, tenant_id) values
    ('KB-B', u_bb, 'Barber B', 'percent', 40, 'available', 'barber', 'BRC-KB', 'TNT-KB');
  select count(*) into v_perm_a from permissions where tenant_id = 'TNT-UTAMA';
  if v_perm_a = 0 then raise exception 'TES GAGAL 0: data awal hak akses toko utama kosong'; end if;

  -- 1. pengaturan toko: kunci yang sama boleh ada di dua tenant, masing-masing tidak saling menimpa
  perform set_config('request.jwt.claims', json_build_object('sub', u_ob)::text, true);
  perform save_shop_settings('{"shop_name": "Toko B Baru"}'::jsonb);
  perform save_shop_settings('{"shop_name": "Toko B Final"}'::jsonb);
  if (select value from shop_settings where tenant_id = 'TNT-KB' and key = 'shop_name') <> 'Toko B Final' then
    raise exception 'TES GAGAL 1: pengaturan tenant B tidak tersimpan/terbarui';
  end if;
  if (select value from shop_settings where tenant_id = 'TNT-UTAMA' and key = 'shop_name') = 'Toko B Final' then
    raise exception 'TES GAGAL 1: pengaturan tenant B menimpa toko utama';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_oa)::text, true);
  perform save_shop_settings('{"shop_name": "Toko Utama Baru"}'::jsonb);
  if (select value from shop_settings where tenant_id = 'TNT-UTAMA' and key = 'shop_name') <> 'Toko Utama Baru'
     or (select value from shop_settings where tenant_id = 'TNT-KB' and key = 'shop_name') <> 'Toko B Final' then
    raise exception 'TES GAGAL 1: pengaturan toko utama salah tempat';
  end if;

  -- 2. hak akses: owner B menyimpan, hak akses toko utama tidak terhapus
  perform set_config('request.jwt.claims', json_build_object('sub', u_ob)::text, true);
  perform save_permissions('{"manager": "dashboard,pos", "cashier": "pos"}'::jsonb);
  if (select count(*) from permissions where tenant_id = 'TNT-UTAMA') <> v_perm_a then
    raise exception 'TES GAGAL 2: menyimpan hak akses tenant B mengubah hak akses toko utama';
  end if;
  if (select allowed_modules from permissions where tenant_id = 'TNT-KB' and role = 'manager') <> 'dashboard,pos' then
    raise exception 'TES GAGAL 2: hak akses tenant B tidak tersimpan';
  end if;
  -- owner utama menyimpan ulang: hak akses tenant B tetap ada
  perform set_config('request.jwt.claims', json_build_object('sub', u_oa)::text, true);
  perform save_permissions('{"manager": "dashboard", "cashier": "pos", "barber": "pos"}'::jsonb);
  -- (jabatan yang tidak dikenal, mis. "cashier", diabaikan; jabatan yang tidak dikirim tidak dihapus)
  if (select string_agg(role || '=' || allowed_modules, ';') from permissions where tenant_id = 'TNT-KB' and role in ('manager', 'cashier')) <> 'manager=dashboard,pos'
     or (select string_agg(role || '=' || allowed_modules, ';' order by role) from permissions where tenant_id = 'TNT-UTAMA' and role in ('manager', 'barber', 'cashier')) <> 'barber=pos;manager=dashboard'
     or (select count(*) from permissions where tenant_id = 'TNT-UTAMA') <> v_perm_a then
    raise exception 'TES GAGAL 2: menyimpan hak akses toko utama mengganggu tenant B';
  end if;

  -- 3. nomor invoice dihitung per tenant
  perform set_config('request.jwt.claims', json_build_object('sub', u_ba)::text, true);
  perform shift_open('{"opening_cash":0}');
  v_inv_a1 := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-001', 'KB-A'))::jsonb)->'transaction'->>'invoice_no';
  v_inv_a2 := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-001', 'KB-A'))::jsonb)->'transaction'->>'invoice_no';
  perform set_config('request.jwt.claims', json_build_object('sub', u_bb)::text, true);
  perform shift_open('{"opening_cash":0}');
  v_inv_b1 := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-KB', 'KB-B'))::jsonb)->'transaction'->>'invoice_no';
  if v_inv_a1 is null or v_inv_b1 is null then
    raise exception 'TES GAGAL 3: nomor invoice tidak dikembalikan (a1=%, b1=%)', v_inv_a1, v_inv_b1;
  end if;
  if v_inv_b1 <> 'INV-' || v_today || '-0001' then
    raise exception 'TES GAGAL 3: invoice pertama tenant B bukan 0001: %', v_inv_b1;
  end if;
  if v_inv_a2 = v_inv_a1 then raise exception 'TES GAGAL 3: nomor invoice toko utama kembar'; end if;
  if (select tenant_id from transactions where invoice_no = v_inv_b1 and tenant_id = 'TNT-KB') is null then
    raise exception 'TES GAGAL 3: transaksi barber B tidak masuk tenant B';
  end if;

  -- 4. nomor invoice tetap unik di dalam satu tenant
  begin
    insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total, payment_method, status, tenant_id)
    values ('TRX-KEMBAR', v_inv_b1, '', u_bb, 0, 0, 0, 'QRIS', 'paid', 'TNT-KB');
    raise exception 'TES GAGAL 4: nomor invoice kembar dalam satu tenant diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  raise notice 'Tes kunci unik per tenant: SEMUA LULUS';
end $test$;
