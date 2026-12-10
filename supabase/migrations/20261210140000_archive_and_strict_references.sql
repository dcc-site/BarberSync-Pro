-- Arsip staf & pelanggan, dan rujukan antar tabel yang lebih ketat.
--
-- Masalah sebelumnya:
-- * Menghapus barber ikut MENGHAPUS PERMANEN riwayat shift (termasuk laci kas), bon karyawan,
--   dan proteksi gaji (foreign key ON DELETE CASCADE). Transaksinya tetap ada tetapi kehilangan
--   nama barber.
-- * Menghapus pelanggan membuat booking/transaksinya kehilangan nama pelanggan.
-- * Jadwal kerja barber yang dihapus tertinggal (tanpa foreign key).
--
-- Sekarang:
-- * barbers.archived_at / customers.archived_at. delete_barber dan delete_customer
--   MENGARSIPKAN data yang sudah punya riwayat (hilang dari daftar dan pilihan, riwayat dan
--   laporan tetap utuh); yang belum punya riwayat tetap dihapus sungguhan.
--   Arsip staf juga memutus tautan akun login (user_id) dan mengubah status menjadi 'off'.
-- * Hapus ditolak bila masih ada shift terbuka atau booking/antrean aktif yang akan datang.
-- * delete_service / delete_product ditolak bila sudah dipakai (booking / riwayat stok atau
--   penjualan): nonaktifkan saja.
-- * get_all_app_data: 'barbers' dan 'customers' hanya yang aktif; yang diarsipkan dikirim ringkas
--   di 'archivedBarbers' / 'archivedCustomers' (untuk menampilkan nama di riwayat).
-- * Staf yang diarsipkan tidak bisa buka shift, tidak bisa dipilih untuk booking/antrean, dan
--   hanya muncul di penggajian sampai bulan ia diarsipkan.
-- * Pelanggan yang diarsipkan lalu booking lagi lewat halaman booking: otomatis dipulihkan.
-- * Foreign key baru (semuanya per tenant):
--   - shift, bon, proteksi gaji, pencairan komisi, booking -> barber: TIDAK ikut terhapus (ditolak);
--   - jadwal mingguan, slot harian, libur -> barber: ikut terhapus bersama barbernya;
--   - item transaksi -> transaksi (ikut terhapus bersama transaksinya);
--   - booking -> pelanggan / layanan; riwayat stok -> produk.
-- * Data sisa (yatim) dibersihkan dulu: jadwal/slot/libur milik barber yang sudah tidak ada, dan
--   booking yang pelanggan/barber/layanannya sudah tidak ada.
-- * clear_sample_data menghapus shift/bon/proteksi gaji secara eksplisit (dulu lewat cascade).
-- Rujukan yang memakai '' sebagai "kosong" (mis. transactions.customer_id, item transaksi)
-- tetap dijaga oleh fungsi, bukan foreign key.

alter table barbers   add column if not exists archived_at text;
alter table customers add column if not exists archived_at text;

-- 1. bersihkan data yatim
delete from barber_schedules x where not exists (select 1 from barbers b where b.tenant_id = x.tenant_id and b.id = x.barber_id);
delete from barber_slot_days x where not exists (select 1 from barbers b where b.tenant_id = x.tenant_id and b.id = x.barber_id);
delete from barber_time_off  x where not exists (select 1 from barbers b where b.tenant_id = x.tenant_id and b.id = x.barber_id);
delete from appointments a
 where not exists (select 1 from customers c where c.tenant_id = a.tenant_id and c.id = a.customer_id)
    or not exists (select 1 from barbers b where b.tenant_id = a.tenant_id and b.id = a.barber_id)
    or not exists (select 1 from services s where s.tenant_id = a.tenant_id and s.id = a.service_id);

-- 2. foreign key
alter table transactions add constraint transactions_tenant_id_id_key unique (tenant_id, id);
alter table customers    add constraint customers_tenant_id_id_key    unique (tenant_id, id);
alter table services     add constraint services_tenant_id_id_key     unique (tenant_id, id);
alter table products     add constraint products_tenant_id_id_key     unique (tenant_id, id);

alter table barber_shifts drop constraint barber_shifts_barber_id_fkey,
  add constraint barber_shifts_barber_id_fkey foreign key (tenant_id, barber_id) references barbers(tenant_id, id);
alter table employee_advances drop constraint employee_advances_barber_id_fkey,
  add constraint employee_advances_barber_id_fkey foreign key (tenant_id, barber_id) references barbers(tenant_id, id);
alter table payroll_protection drop constraint payroll_protection_barber_id_fkey,
  add constraint payroll_protection_barber_id_fkey foreign key (tenant_id, barber_id) references barbers(tenant_id, id);
alter table commission_payouts add constraint commission_payouts_barber_id_fkey
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id);

alter table barber_schedules add constraint barber_schedules_barber_id_fkey
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade;
alter table barber_slot_days add constraint barber_slot_days_barber_id_fkey
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade;
alter table barber_time_off add constraint barber_time_off_barber_id_fkey
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade;

alter table transaction_items add constraint transaction_items_transaction_id_fkey
  foreign key (tenant_id, transaction_id) references transactions(tenant_id, id) on delete cascade;
alter table appointments add constraint appointments_customer_id_fkey
  foreign key (tenant_id, customer_id) references customers(tenant_id, id);
alter table appointments add constraint appointments_barber_id_fkey
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id);
alter table appointments add constraint appointments_service_id_fkey
  foreign key (tenant_id, service_id) references services(tenant_id, id);
alter table stock_logs add constraint stock_logs_product_id_fkey
  foreign key (tenant_id, product_id) references products(tenant_id, id);

-- 3. hapus = arsip bila sudah punya riwayat
create or replace function delete_barber(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b barbers%rowtype; v_today date := (now() at time zone 'Asia/Jakarta')::date; v_n int;
begin
  perform app_assert(array['owner']);
  select * into b from barbers where id = p_id and archived_at is null for update;
  if not found then raise exception 'Data Barber tidak ditemukan.'; end if;
  if exists (select 1 from barber_shifts where barber_id = p_id and closed_at is null) then
    raise exception '% masih punya shift yang terbuka. Tutup shift-nya dulu, lalu hapus lagi.', b.name;
  end if;
  select count(*) into v_n from appointments
   where barber_id = p_id and appointment_date >= v_today and status in ('pending', 'confirmed', 'waiting', 'in_progress');
  if v_n > 0 then
    raise exception '% masih punya % booking/antrean aktif. Pindahkan ke barber lain atau batalkan dulu.', b.name, v_n;
  end if;
  if exists (select 1 from barber_shifts where barber_id = p_id)
     or exists (select 1 from transaction_items where barber_id = p_id)
     or exists (select 1 from transactions t where t.tip_barber_id = p_id
                   or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(t.tips) = 'array' then t.tips else '[]'::jsonb end) x
                               where x->>'barber_id' = p_id))
     or exists (select 1 from commission_payouts where barber_id = p_id)
     or exists (select 1 from employee_advances where barber_id = p_id)
     or exists (select 1 from payroll_protection where barber_id = p_id)
     or exists (select 1 from appointments where barber_id = p_id) then
    update barbers set archived_at = now_wib(), status = 'off', user_id = null where id = p_id;
    perform log_activity('ARCHIVE_BARBER', 'Mengarsipkan staf ' || b.name);
    return jsonb_build_object('success', true, 'archived', true,
      'message', b.name || ' diarsipkan: tidak muncul lagi di daftar, tetapi riwayat transaksi, shift, bon, dan laporannya tetap tersimpan.');
  end if;
  delete from barbers where id = p_id;
  return jsonb_build_object('success', true, 'archived', false, 'message', 'Data Barber berhasil dihapus.');
end $$;

create or replace function delete_customer(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c customers%rowtype; v_today date := (now() at time zone 'Asia/Jakarta')::date; v_n int;
begin
  perform app_assert(array['owner','manager']);
  select * into c from customers where id = p_id and archived_at is null for update;
  if not found then raise exception 'Pelanggan tidak ditemukan.'; end if;
  select count(*) into v_n from appointments
   where customer_id = p_id and appointment_date >= v_today and status in ('pending', 'confirmed', 'waiting', 'in_progress');
  if v_n > 0 then
    raise exception 'Pelanggan ini masih punya % booking/antrean aktif. Selesaikan atau batalkan dulu.', v_n;
  end if;
  if exists (select 1 from transactions where customer_id = p_id)
     or exists (select 1 from appointments where customer_id = p_id) then
    update customers set archived_at = now_wib() where id = p_id;
    return jsonb_build_object('success', true, 'archived', true,
      'message', c.name || ' diarsipkan: tidak muncul lagi di daftar, tetapi riwayat transaksi dan booking-nya tetap tersimpan.');
  end if;
  delete from customers where id = p_id;
  return jsonb_build_object('success', true, 'archived', false, 'message', 'Pelanggan berhasil dihapus.');
end $$;

create or replace function delete_service(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  if not exists (select 1 from services where id = p_id) then raise exception 'Layanan tidak ditemukan.'; end if;
  if exists (select 1 from appointments where service_id = p_id) then
    raise exception 'Layanan ini sudah dipakai di booking/antrean, jadi tidak bisa dihapus agar riwayatnya tetap utuh. Nonaktifkan saja layanan ini.';
  end if;
  delete from services where id = p_id;
  return jsonb_build_object('success', true, 'message', 'Layanan berhasil dihapus.');
end $$;

create or replace function delete_product(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  if not exists (select 1 from products where id = p_id) then raise exception 'Produk tidak ditemukan.'; end if;
  if exists (select 1 from stock_logs where product_id = p_id)
     or exists (select 1 from transaction_items where item_type = 'product' and item_id = p_id) then
    raise exception 'Produk ini sudah punya riwayat stok/penjualan, jadi tidak bisa dihapus agar laporannya tetap utuh. Nonaktifkan saja produk ini.';
  end if;
  delete from products where id = p_id;
  return jsonb_build_object('success', true, 'message', 'Produk berhasil dihapus.');
end $$;

-- 4. tambalan pada fungsi panjang (pola anchor seperti migrasi sebelumnya)
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

select pg_temp.tambal('public.get_all_app_data()',
  $a$end order by b.id), '[]'::jsonb) from barbers b),$a$,
  $a$end order by b.id), '[]'::jsonb) from barbers b where b.archived_at is null),
    'archivedBarbers', (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'staff_role', b.staff_role,
        'branch_id', b.branch_id, 'archived_at', b.archived_at) order by b.id), '[]'::jsonb)
      from barbers b where b.archived_at is not null),$a$);
select pg_temp.tambal('public.get_all_app_data()',
  $a$'customers', (select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at), '[]'::jsonb) from customers c),$a$,
  $a$'customers', (select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at), '[]'::jsonb) from customers c where c.archived_at is null),
    'archivedCustomers', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'phone', c.phone,
        'archived_at', c.archived_at) order by c.created_at), '[]'::jsonb)
      from customers c where c.archived_at is not null),$a$);
select pg_temp.tambal('public.get_live_updates()',
  $a$from customers c where c.id in (select a.customer_id$a$,
  $a$from customers c where c.archived_at is null and c.id in (select a.customer_id$a$);
select pg_temp.tambal('public.public_create_booking(jsonb)',
  $a$  select id into v_cust from customers where phone = v_phone limit 1;$a$,
  $a$  select id into v_cust from customers where phone = v_phone order by (archived_at is not null) limit 1;
  update customers set archived_at = null where id = v_cust and archived_at is not null;$a$);
select pg_temp.tambal('public.save_appointment(jsonb)',
  $a$  perform pg_advisory_xact_lock(hashtext('bs_appointment'));
  v_type := $a$,
  $a$  perform pg_advisory_xact_lock(hashtext('bs_appointment'));
  if exists (select 1 from barbers where id = payload->>'barber_id' and archived_at is not null) then
    raise exception 'Barber ini sudah diarsipkan. Pilih barber lain.';
  end if;
  if exists (select 1 from customers where id = payload->>'customer_id' and archived_at is not null) then
    raise exception 'Pelanggan ini sudah diarsipkan. Pilih atau tambahkan pelanggan lain.';
  end if;
  v_type := $a$);
select pg_temp.tambal('public.shift_open(jsonb)',
  $a$  v_b := shift_target(payload->>'barber_id');$a$,
  $a$  v_b := shift_target(payload->>'barber_id');
  if exists (select 1 from barbers where id = v_b and archived_at is not null) then
    raise exception 'Staf ini sudah diarsipkan sehingga tidak bisa membuka shift.';
  end if;$a$);
select pg_temp.tambal('public.update_barber_status(text,text)',
  $a$update barbers set status = p_status where id = p_id;$a$,
  $a$update barbers set status = p_status where id = p_id and archived_at is null;$a$);
select pg_temp.tambal('public.payroll_rows(text)',
  $a$for r in select b.id from barbers b order by b.name loop$a$,
  $a$for r in select b.id from barbers b where b.archived_at is null or p_month <= left(b.archived_at, 7) order by b.name loop$a$);
select pg_temp.tambal('public.clear_sample_data()',
  $a$  delete from barbers where true;$a$,
  $a$  delete from barber_shifts where true;
  delete from employee_advances where true;
  delete from payroll_protection where true;
  delete from barbers where true;$a$);
