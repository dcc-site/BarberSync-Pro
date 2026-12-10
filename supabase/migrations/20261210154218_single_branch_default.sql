-- Toko dengan satu cabang aktif: staf yang belum ditugaskan ke cabang ("Semua cabang") otomatis
-- dianggap bekerja di cabang itu.
--
-- Ditemukan saat uji coba toko baru di produksi: Owner menambah Kasir dengan pilihan cabang bawaan,
-- lalu Kasir tidak bisa menerima pembayaran ("Akun Anda belum ditugaskan ke cabang"), padahal toko
-- hanya punya satu cabang. Toko dengan lebih dari satu cabang aktif tidak berubah: staf tetap harus
-- ditugaskan ke cabang.
--
-- * single_active_branch(): id cabang bila toko (tenant yang sedang dipakai) punya tepat satu
--   cabang aktif; selain itu null.
-- * my_work_branch() dan barber_branch_on() memakainya sebagai pilihan terakhir, sehingga transaksi,
--   shift, dan pembagian gaji per cabang tercatat di cabang tersebut.

create or replace function single_active_branch() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select min(id) from branches where is_active having count(*) = 1
$$;
alter function single_active_branch() owner to barbersync_app;
revoke all on function single_active_branch() from public;

create or replace function my_work_branch() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when (select role from profiles where id = auth.uid()) = 'owner' then null else coalesce(
    (select sh.branch_id from barber_shifts sh join barbers b on b.id = sh.barber_id
      where b.user_id = auth.uid() and sh.closed_at is null and sh.branch_id is not null
      order by sh.opened_at desc limit 1),
    (select s.branch_id from barber_schedules s join barbers b on b.id = s.barber_id
      where b.user_id = auth.uid() and s.is_working
        and s.weekday = extract(dow from (now() at time zone 'Asia/Jakarta'))::int
        and s.branch_id is not null and exists (select 1 from branches br where br.id = s.branch_id and br.is_active)
      limit 1),
    my_branch(),
    single_active_branch()) end
$$;

create or replace function barber_branch_on(p_barber text, p_date date) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(
    (select s.branch_id from barber_schedules s
      where s.barber_id = p_barber and s.weekday = extract(dow from p_date)::int),
    (select b.branch_id from barbers b where b.id = p_barber),
    single_active_branch())
$$;
