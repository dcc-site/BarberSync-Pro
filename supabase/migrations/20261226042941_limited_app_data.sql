-- Data yang dimuat saat aplikasi dibuka dibatasi: bulan ini dan bulan lalu, data lama diambil saat diperlukan.
-- * get_recent_app_data(p_from): isi get_all_app_data, tetapi transaksi, item transaksi, booking, dan riwayat stok
--   hanya sejak historyFrom (awal bulan lalu, atau p_from bila lebih lama), ditambah ringkasan app_history_summary.
-- * get_app_history(p_from, p_until): keempat data itu untuk rentang lama (p_until tidak termasuk).
-- * get_all_app_data() tetap mengirim semuanya, untuk aplikasi versi lama yang masih terbuka.
-- Aturan siapa boleh melihat apa tetap satu tempat, di get_all_app_data. Rentangnya dikirim lewat pengaturan
-- transaksi barbersync.data_from / barbersync.data_until, yang hanya bisa mempersempit data.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

select pg_temp.tambal('public.get_all_app_data()', $a$  v_home text;
$a$, $b$  v_home text;
  v_from text := nullif(current_setting('barbersync.data_from', true), '');
  v_until text := nullif(current_setting('barbersync.data_until', true), '');
$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$from appointments a),$a$,
  $b$from appointments a
        where (v_from is null or a.appointment_date >= v_from::date) and (v_until is null or a.appointment_date < v_until::date)),$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$from transactions t
        where $a$, $b$from transactions t
        where (v_from is null or t.created_at >= v_from) and (v_until is null or t.created_at < v_until) and $b$);
select pg_temp.tambal('public.get_all_app_data()', $a$from transaction_items i
        where $a$, $b$from transaction_items i
        where (v_from is null and v_until is null or i.transaction_id in (select td.id from transactions td
               where (v_from is null or td.created_at >= v_from) and (v_until is null or td.created_at < v_until))) and $b$);
select pg_temp.tambal('public.get_all_app_data()', $a$from stock_logs l where v_cost$a$,
  $b$from stock_logs l where v_cost and (v_from is null or l.created_at >= v_from) and (v_until is null or l.created_at < v_until)$b$);

-- Angka sepanjang waktu yang tampil tanpa memuat riwayat lama. Syarat transaksi yang terlihat harus sama dengan
-- get_all_app_data; tests/limited_app_data_test.sql membandingkannya untuk setiap jabatan.
create function app_history_summary(p_from date) returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare
  v_role text := app_assert(null);
  v_uid uuid := auth.uid();
  v_branch text := my_work_branch();
  v_my_barber text;
begin
  select id into v_my_barber from barbers where user_id = v_uid limit 1;
  return (
    with terlihat as (
      select t.id, t.customer_id, t.status, t.created_at from transactions t
      where case when v_role = 'barber' then false else v_branch is null or t.branch_id = v_branch end
         or t.cashier_id = v_uid
         or exists (select 1 from transaction_items i where i.transaction_id = t.id and i.barber_id = v_my_barber)
    )
    select jsonb_build_object(
      -- jumlah tiap layanan terjual (Layanan Populer di Dashboard)
      'serviceSold', (select coalesce(jsonb_object_agg(x.item_id, x.n), '{}'::jsonb) from (
          select i.item_id, sum(coalesce(nullif(i.qty, 0), 1)) n from transaction_items i join terlihat t on t.id = i.transaction_id
          where i.item_type = 'service' and i.item_id is not null and (v_role <> 'barber' or i.barber_id = v_my_barber)
          group by i.item_id) x),
      -- kunjungan terakhir tiap pelanggan (Kasir)
      'customerLastVisit', (select coalesce(jsonb_object_agg(x.customer_id, x.d), '{}'::jsonb) from (
          select t.customer_id, max(t.created_at) d from terlihat t
          where t.status = 'paid' and t.customer_id <> '' group by t.customer_id) x),
      -- jumlah booking sebelum p_from (angka di tab Riwayat dan Semua halaman Booking)
      'bookingsBefore', (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from (
          select a.branch_id, a.barber_id, count(*) n from appointments a
          where a.type = 'booking' and a.appointment_date < p_from group by a.branch_id, a.barber_id) x)
    )
  );
end $f$;

create function get_recent_app_data(p_from date default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare
  v_from date := (date_trunc('month', today_wib()::date) - interval '1 month')::date;
  r jsonb;
begin
  v_from := least(v_from, p_from);
  perform set_config('barbersync.data_from', to_char(v_from, 'YYYY-MM-DD'), true);
  perform set_config('barbersync.data_until', '', true);
  r := get_all_app_data();
  perform set_config('barbersync.data_from', '', true);
  return r || app_history_summary(v_from) || jsonb_build_object('historyFrom', to_char(v_from, 'YYYY-MM-DD'));
end $f$;

create function get_app_history(p_from date, p_until date) returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare r jsonb;
begin
  if p_from is null or p_until is null or p_from >= p_until then raise exception 'Rentang tanggal riwayat tidak valid.'; end if;
  perform set_config('barbersync.data_from', to_char(p_from, 'YYYY-MM-DD'), true);
  perform set_config('barbersync.data_until', to_char(p_until, 'YYYY-MM-DD'), true);
  r := get_all_app_data();
  perform set_config('barbersync.data_from', '', true);
  perform set_config('barbersync.data_until', '', true);
  return jsonb_build_object(
    'historyFrom', to_char(p_from, 'YYYY-MM-DD'),
    'transactions', r->'transactions', 'transactionItems', r->'transactionItems',
    'appointments', r->'appointments', 'stockLogs', r->'stockLogs',
    'bookingsBefore', app_history_summary(p_from)->'bookingsBefore');
end $f$;

alter function app_history_summary(date) owner to barbersync_app;
alter function get_recent_app_data(date) owner to barbersync_app;
alter function get_app_history(date, date) owner to barbersync_app;
revoke all on function app_history_summary(date) from public, anon, authenticated;
revoke all on function get_recent_app_data(date) from public, anon;
revoke all on function get_app_history(date, date) from public, anon;
grant execute on function get_recent_app_data(date) to authenticated;
grant execute on function get_app_history(date, date) to authenticated;
