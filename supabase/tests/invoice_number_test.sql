-- Tes nomor invoice harian (kunci per toko, nomor tertinggi + 1). Dijalankan oleh verify.sh
-- di dalam transaksi yang dibatalkan.
do $test$
declare
  u_ba uuid := gen_random_uuid(); u_bb uuid := gen_random_uuid();
  v_items text := '[{"item_type":"service","item_id":"%s","item_name":"Haircut","barber_id":"%s","qty":1,"unit_price":65000}]';
  v_today text := to_char(now() at time zone 'Asia/Jakarta', 'YYYYMMDD');
  v_inv text; d text := pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure);
begin
  -- 0. kunci antrean per toko, bukan global
  if position($a$hashtext('bs_create_transaction:' || coalesce(current_tenant_id(), default_tenant_id()))$a$ in d) = 0
     or position($a$hashtext('bs_create_transaction'))$a$ in d) > 0 then
    raise exception 'TES GAGAL 0: kunci create_transaction belum per toko';
  end if;
  if (select pg_get_userbyid(proowner) from pg_proc where oid = 'public.create_transaction(jsonb)'::regprocedure) <> 'barbersync_app' then
    raise exception 'TES GAGAL 0: pemilik create_transaction berubah';
  end if;

  insert into tenants(id, slug, name) values ('TNT-NV', 'nota-b', 'Nota B');
  insert into auth.users(id, email) values (u_ba, 'nva@t'), (u_bb, 'nvb@t');
  insert into profiles(id, name, email, role, status) values (u_ba, 'Barber A', 'nva@t', 'barber', 'active');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_bb, 'Barber B', 'nvb@t', 'barber', 'active', 'TNT-NV');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('NV-A', u_ba, 'Barber A', 'percent', 40, 'available', 'barber', 'BRC-001');
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('BRC-NV', 'Cabang B', '', '', true, 'TNT-NV');
  insert into services(id, name, category, duration_minutes, price, is_active, tenant_id) values
    ('SRV-NV', 'Haircut B', 'Haircut', 45, 65000, true, 'TNT-NV');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id, tenant_id) values
    ('NV-B', u_bb, 'Barber B', 'percent', 40, 'available', 'barber', 'BRC-NV', 'TNT-NV');

  -- 1. ada celah: hari ini hanya nomor 0002 (0001 hilang). Cara lama memberi 0002 lagi (gagal).
  delete from transaction_items where transaction_id in (select id from transactions where tenant_id = 'TNT-UTAMA' and invoice_no like 'INV-' || v_today || '-%');
  delete from transactions where tenant_id = 'TNT-UTAMA' and invoice_no like 'INV-' || v_today || '-%';
  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total, payment_method, status)
  values ('TRX-NV-GAP', 'INV-' || v_today || '-0002', '', u_ba, 0, 0, 0, 'QRIS', 'paid');
  perform set_config('request.jwt.claims', json_build_object('sub', u_ba)::text, true);
  perform shift_open('{"opening_cash":0}');
  v_inv := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-001', 'NV-A'))::jsonb)->'transaction'->>'invoice_no';
  if v_inv <> 'INV-' || v_today || '-0003' then
    raise exception 'TES GAGAL 1: dengan celah, nomor berikutnya harus 0003, didapat %', v_inv;
  end if;

  -- 2. lewat 9999 sehari: tidak terpotong ke 4 digit
  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total, payment_method, status)
  values ('TRX-NV-9999', 'INV-' || v_today || '-9999', '', u_ba, 0, 0, 0, 'QRIS', 'paid');
  v_inv := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-001', 'NV-A'))::jsonb)->'transaction'->>'invoice_no';
  if v_inv <> 'INV-' || v_today || '-10000' then
    raise exception 'TES GAGAL 2: setelah 9999 harus 10000, didapat %', v_inv;
  end if;
  v_inv := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-001', 'NV-A'))::jsonb)->'transaction'->>'invoice_no';
  if v_inv <> 'INV-' || v_today || '-10001' then
    raise exception 'TES GAGAL 2: setelah 10000 harus 10001, didapat %', v_inv;
  end if;

  -- 3. toko lain tidak terpengaruh nomor toko utama, dan nomornya berurutan
  perform set_config('request.jwt.claims', json_build_object('sub', u_bb)::text, true);
  perform shift_open('{"opening_cash":0}');
  v_inv := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-NV', 'NV-B'))::jsonb)->'transaction'->>'invoice_no';
  if v_inv <> 'INV-' || v_today || '-0001' then
    raise exception 'TES GAGAL 3: invoice pertama toko B harus 0001, didapat %', v_inv;
  end if;
  v_inv := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-NV', 'NV-B'))::jsonb)->'transaction'->>'invoice_no';
  if v_inv <> 'INV-' || v_today || '-0002' then
    raise exception 'TES GAGAL 3: invoice kedua toko B harus 0002, didapat %', v_inv;
  end if;

  -- 4. nomor hari lain tidak ikut dihitung
  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total, payment_method, status, tenant_id)
  values ('TRX-NV-OLD', 'INV-19990101-0500', '', u_bb, 0, 0, 0, 'QRIS', 'paid', 'TNT-NV');
  v_inv := create_transaction(format('{"payment_method":"QRIS","items":%s}', format(v_items, 'SRV-NV', 'NV-B'))::jsonb)->'transaction'->>'invoice_no';
  if v_inv <> 'INV-' || v_today || '-0003' then
    raise exception 'TES GAGAL 4: nomor hari lain ikut terhitung, didapat %', v_inv;
  end if;

  raise notice 'Tes nomor invoice: SEMUA LULUS';
end $test$;
