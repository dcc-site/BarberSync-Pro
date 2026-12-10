-- Tes arsip staf/pelanggan dan rujukan antar tabel yang ketat. Dijalankan oleh verify.sh di dalam
-- transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_res jsonb; v_data jsonb; v_month text := to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM');
begin
  insert into auth.users(id, email) values (u_o, 'aro@t'), (u_b, 'arb@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner Arsip', 'aro@t', 'owner', 'active'), (u_b, 'Barber Arsip', 'arb@t', 'barber', 'active');
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);

  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('AR-RIWAYAT', u_b, 'Barber Riwayat', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('AR-BARU', null, 'Barber Baru', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('AR-SHIFT', null, 'Barber Shift', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('AR-BOOK', null, 'Barber Booking', 'percent', 40, 'available', 'barber', 'BRC-001');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time) values
    ('AR-BARU', 1, true, '09:00', '17:00'), ('AR-RIWAYAT', 1, true, '09:00', '17:00');
  insert into customers(id, name, phone) values
    ('AR-C-RIWAYAT', 'Pelanggan Riwayat', '6281100000001'),
    ('AR-C-BARU', 'Pelanggan Baru', '6281100000002'),
    ('AR-C-BOOK', 'Pelanggan Booking', '6281100000003');
  insert into services(id, name, category, duration_minutes, price, is_active) values
    ('AR-SRV-PAKAI', 'Layanan Dipakai', 'Haircut', 30, 50000, true),
    ('AR-SRV-BEBAS', 'Layanan Bebas', 'Haircut', 30, 50000, true);
  insert into products(id, name, category, sell_price, stock, is_active) values
    ('AR-PRD-LOG', 'Produk Ber-log', 'Pomade', 50000, 5, true),
    ('AR-PRD-BEBAS', 'Produk Bebas', 'Pomade', 50000, 0, true);
  insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes)
  values ('AR-STK', 'AR-PRD-LOG', 'restock', 5, 5, '', 'stok awal');

  -- riwayat: transaksi untuk barber & pelanggan, booking lama memakai layanan
  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total, payment_method, status, created_at)
  values ('AR-TRX', 'INV-AR-0001', 'AR-C-RIWAYAT', u_o, 50000, 0, 50000, 'QRIS', 'paid', v_month || '-01T10:00:00+07:00');
  insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id, qty, unit_price, discount, subtotal, commission_amount)
  values ('AR-TRXI', 'AR-TRX', 'service', 'SRV-001', 'Haircut', 'AR-RIWAYAT', 1, 50000, 0, 50000, 20000);
  insert into appointments(id, type, queue_number, customer_id, barber_id, service_id, appointment_date, appointment_time, status)
  values ('AR-APT-LAMA', 'booking', 'B-901', 'AR-C-RIWAYAT', 'AR-RIWAYAT', 'AR-SRV-PAKAI', v_today - 10, '10:00', 'done'),
         ('AR-APT-AKTIF', 'booking', 'B-902', 'AR-C-BOOK', 'AR-BOOK', 'SRV-001', v_today + 2, '11:00', 'confirmed');
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, opening_cash)
  values ('AR-SHF', 'AR-SHIFT', 'BRC-001', v_today, now(), 0);

  -- 1. barber tanpa riwayat: dihapus sungguhan, jadwalnya ikut terhapus
  v_res := delete_barber('AR-BARU');
  if (v_res->>'archived')::boolean or exists (select 1 from barbers where id = 'AR-BARU')
     or exists (select 1 from barber_schedules where barber_id = 'AR-BARU') then
    raise exception 'TES GAGAL 1: barber tanpa riwayat tidak terhapus bersih: %', v_res;
  end if;

  -- 2. barber dengan riwayat: diarsipkan
  v_res := delete_barber('AR-RIWAYAT');
  if not (v_res->>'archived')::boolean then raise exception 'TES GAGAL 2: barber berriwayat tidak diarsipkan: %', v_res; end if;
  if not exists (select 1 from barbers where id = 'AR-RIWAYAT' and archived_at is not null and status = 'off' and user_id is null) then
    raise exception 'TES GAGAL 2: kolom arsip barber tidak sesuai';
  end if;
  if not exists (select 1 from transaction_items where id = 'AR-TRXI' and barber_id = 'AR-RIWAYAT') then
    raise exception 'TES GAGAL 2: riwayat transaksi barber berubah';
  end if;
  v_data := get_all_app_data();
  if exists (select 1 from jsonb_array_elements(v_data->'barbers') x where x->>'id' = 'AR-RIWAYAT')
     or not exists (select 1 from jsonb_array_elements(v_data->'archivedBarbers') x where x->>'id' = 'AR-RIWAYAT' and x->>'name' = 'Barber Riwayat') then
    raise exception 'TES GAGAL 2: daftar barber/arsip di get_all_app_data salah';
  end if;
  if exists (select 1 from jsonb_array_elements(public_booking_options()->'barbers') x where x->>'id' = 'AR-RIWAYAT') then
    raise exception 'TES GAGAL 2: barber arsip masih tampil di booking publik';
  end if;
  begin
    perform update_barber_status('AR-RIWAYAT', 'available');
    raise exception 'TES GAGAL 2: status barber arsip masih bisa diubah';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform shift_open(jsonb_build_object('barber_id', 'AR-RIWAYAT', 'opening_cash', 0));
    raise exception 'TES GAGAL 2: barber arsip masih bisa buka shift';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform save_appointment(jsonb_build_object('type', 'walk_in', 'customer_id', 'AR-C-BARU', 'barber_id', 'AR-RIWAYAT',
                                                'service_id', 'SRV-001', 'appointment_date', v_today));
    raise exception 'TES GAGAL 2: barber arsip masih bisa dipilih untuk antrean';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  -- penggajian: muncul di bulan arsip, tidak muncul di bulan sesudahnya
  if not exists (select 1 from jsonb_array_elements(payroll_rows(v_month)) x where x->>'barber_id' = 'AR-RIWAYAT') then
    raise exception 'TES GAGAL 2: barber arsip hilang dari penggajian bulan arsipnya';
  end if;
  if exists (select 1 from jsonb_array_elements(payroll_rows(to_char(v_today + 40, 'YYYY-MM'))) x where x->>'barber_id' = 'AR-RIWAYAT') then
    raise exception 'TES GAGAL 2: barber arsip masih muncul di penggajian bulan berikutnya';
  end if;
  -- hapus lagi: sudah tidak ditemukan (tidak dobel arsip)
  begin
    perform delete_barber('AR-RIWAYAT');
    raise exception 'TES GAGAL 2: barber arsip masih bisa dihapus lagi';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 3. barber dengan shift terbuka / booking aktif: ditolak
  begin
    perform delete_barber('AR-SHIFT');
    raise exception 'TES GAGAL 3: barber dengan shift terbuka terhapus';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform delete_barber('AR-BOOK');
    raise exception 'TES GAGAL 3: barber dengan booking aktif terhapus';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 4. pelanggan
  v_res := delete_customer('AR-C-BARU');
  if (v_res->>'archived')::boolean or exists (select 1 from customers where id = 'AR-C-BARU') then
    raise exception 'TES GAGAL 4: pelanggan tanpa riwayat tidak terhapus';
  end if;
  v_res := delete_customer('AR-C-RIWAYAT');
  if not (v_res->>'archived')::boolean or not exists (select 1 from customers where id = 'AR-C-RIWAYAT' and archived_at is not null) then
    raise exception 'TES GAGAL 4: pelanggan berriwayat tidak diarsipkan';
  end if;
  v_data := get_all_app_data();
  if exists (select 1 from jsonb_array_elements(v_data->'customers') x where x->>'id' = 'AR-C-RIWAYAT')
     or not exists (select 1 from jsonb_array_elements(v_data->'archivedCustomers') x where x->>'id' = 'AR-C-RIWAYAT') then
    raise exception 'TES GAGAL 4: daftar pelanggan/arsip di get_all_app_data salah';
  end if;
  begin
    perform delete_customer('AR-C-BOOK');
    raise exception 'TES GAGAL 4: pelanggan dengan booking aktif terhapus';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 5. layanan & produk
  begin
    perform delete_service('AR-SRV-PAKAI');
    raise exception 'TES GAGAL 5: layanan yang dipakai booking terhapus';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform delete_service('AR-SRV-BEBAS');
  if exists (select 1 from services where id = 'AR-SRV-BEBAS') then raise exception 'TES GAGAL 5: layanan bebas tidak terhapus'; end if;
  begin
    perform delete_product('AR-PRD-LOG');
    raise exception 'TES GAGAL 5: produk dengan riwayat stok terhapus';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform delete_product('AR-PRD-BEBAS');
  if exists (select 1 from products where id = 'AR-PRD-BEBAS') then raise exception 'TES GAGAL 5: produk bebas tidak terhapus'; end if;

  -- 6. database sendiri menolak rujukan rusak
  begin
    delete from barbers where id = 'AR-SHIFT';
    raise exception 'TES GAGAL 6: hapus barber langsung ikut menghapus shift';
  exception when foreign_key_violation then null;
  end;
  begin
    insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id, qty, unit_price, discount, subtotal, commission_amount)
    values ('AR-YATIM', 'TRX-TIDAK-ADA', 'service', 'SRV-001', 'X', '', 1, 0, 0, 0, 0);
    raise exception 'TES GAGAL 6: item transaksi tanpa transaksi diterima';
  exception when foreign_key_violation then null;
  end;
  begin
    insert into appointments(id, type, queue_number, customer_id, barber_id, service_id, appointment_date, appointment_time, status)
    values ('AR-APT-YATIM', 'booking', 'B-999', 'CST-TIDAK-ADA', 'AR-BOOK', 'SRV-001', v_today, '12:00', 'pending');
    raise exception 'TES GAGAL 6: booking dengan pelanggan tak dikenal diterima';
  exception when foreign_key_violation then null;
  end;
  delete from transactions where id = 'AR-TRX';
  if exists (select 1 from transaction_items where id = 'AR-TRXI') then
    raise exception 'TES GAGAL 6: item transaksi tidak ikut terhapus bersama transaksinya';
  end if;

  -- 7. hapus data contoh tetap berjalan dengan aturan baru
  perform clear_sample_data();
  if exists (select 1 from barbers) or exists (select 1 from barber_shifts) or exists (select 1 from customers) then
    raise exception 'TES GAGAL 7: clear_sample_data tidak menghapus semua data';
  end if;

  raise notice 'Tes arsip & rujukan ketat: SEMUA LULUS';
end $test$;
