-- =========================================================================
-- Shift + laci kas per barber
-- - Semua staf WAJIB buka shift (tidak bisa dimatikan lagi)
-- - Buka shift: modal awal laci kas. Tutup shift: hitung uang fisik (hitung buta),
--   kas seharusnya & selisih dihitung server.
-- - Setiap item transaksi dicatat ke shift (laci) barber yang melayani.
--   Produk -> laci barber layanan pertama di transaksi; transaksi tanpa layanan ->
--   laci orang yang memproses pembayaran.
-- - Transaksi hanya bisa diproses bila yang memproses DAN barber yang melayani
--   sedang buka shift.
-- =========================================================================

alter table barber_shifts
  add column if not exists opening_cash numeric,
  add column if not exists closing_cash numeric,
  add column if not exists expected_cash numeric,
  add column if not exists cash_diff numeric;

alter table transactions add column if not exists shift_id text;
alter table transaction_items
  add column if not exists shift_id text,
  add column if not exists net_amount numeric;
create index if not exists idx_trx_items_shift on transaction_items(shift_id);

insert into shop_settings(key, value) values ('shift_required', 'true')
on conflict (key) do update set value = 'true';

-- Shift terbuka milik seorang barber (null bila belum buka shift)
create or replace function open_shift_id(p_barber text) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select id from barber_shifts where barber_id = p_barber and closed_at is null order by opened_at desc limit 1
$$;
revoke all on function open_shift_id(text) from public, anon, authenticated;

-- Ringkasan isi laci sebuah shift (dipakai saat tutup shift & laporan)
create or replace function shift_cash_summary(p_shift text) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  with it as (
    select ti.*, t.payment_method, t.id trx
      from transaction_items ti join transactions t on t.id = ti.transaction_id
     where ti.shift_id = p_shift and t.status = 'paid'
  )
  select jsonb_build_object(
    'trx_count', (select count(distinct trx) from it),
    'total', (select coalesce(sum(net_amount), 0) from it),
    'cash_sales', (select coalesce(sum(net_amount), 0) from it where payment_method = 'Tunai'),
    'commission', (select coalesce(sum(commission_amount), 0) from it),
    'by_method', (select coalesce(jsonb_agg(jsonb_build_object('method', m, 'count', c, 'amount', a) order by a desc), '[]'::jsonb)
                    from (select payment_method m, count(distinct trx) c, sum(net_amount) a from it group by 1) x),
    'services', (select coalesce(jsonb_agg(jsonb_build_object('name', n, 'qty', q, 'amount', a) order by a desc), '[]'::jsonb)
                   from (select item_name n, sum(qty) q, sum(net_amount) a from it where item_type = 'service' group by 1) x),
    'products', (select coalesce(jsonb_agg(jsonb_build_object('name', n, 'qty', q, 'amount', a) order by a desc), '[]'::jsonb)
                   from (select item_name n, sum(qty) q, sum(net_amount) a from it where item_type = 'product' group by 1) x)
  )
$$;
revoke all on function shift_cash_summary(text) from public, anon, authenticated;

create or replace function shift_open(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_b text; v_today date := (now() at time zone 'Asia/Jakarta')::date; v_name text; v_id text; v_cash numeric;
begin
  v_b := shift_target(payload->>'barber_id');
  begin
    v_cash := nullif(trim(coalesce(payload->>'opening_cash', '')), '')::numeric;
  exception when others then raise exception 'Modal awal laci kas tidak valid.';
  end;
  if v_cash is null then raise exception 'Isi modal awal laci kas (isi 0 jika laci kosong).'; end if;
  if v_cash < 0 then raise exception 'Modal awal laci kas tidak boleh negatif.'; end if;

  perform pg_advisory_xact_lock(hashtext('bs_shift_' || v_b));
  update barber_shifts set closed_at = opened_at, duration_minutes = 0, forgot_close = true,
         close_note = 'Tidak ditutup (otomatis saat buka shift berikutnya)'
   where barber_id = v_b and closed_at is null and shift_date < v_today;
  if exists (select 1 from barber_shifts where barber_id = v_b and closed_at is null) then
    raise exception 'Shift masih terbuka. Tutup shift terlebih dahulu.';
  end if;
  v_id := gen_id('SHF');
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, open_lat, open_lng, open_acc, open_note, opened_by, opening_cash)
  values (v_id, v_b, (select branch_id from barbers where id = v_b), v_today, now(),
          nullif(payload->>'lat', '')::numeric, nullif(payload->>'lng', '')::numeric, nullif(payload->>'acc', '')::numeric,
          left(trim(coalesce(payload->>'note', '')), 200), auth.uid(), v_cash);
  select name into v_name from barbers where id = v_b;
  perform log_activity('SHIFT_OPEN', 'Buka shift ' || v_name || ' (modal awal ' || v_cash || ')');
  return jsonb_build_object('success', true, 'id', v_id,
    'message', 'Shift ' || v_name || ' dibuka pukul ' || to_char(now() at time zone 'Asia/Jakarta', 'HH24:MI') || '. Selamat bekerja!');
end $$;
revoke all on function shift_open(jsonb) from public, anon;
grant execute on function shift_open(jsonb) to authenticated;

create or replace function shift_close(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_b text; s barber_shifts%rowtype; v_name text; v_min int; v_count numeric; v_sum jsonb; v_expected numeric;
begin
  v_b := shift_target(payload->>'barber_id');
  begin
    v_count := nullif(trim(coalesce(payload->>'closing_cash', '')), '')::numeric;
  exception when others then raise exception 'Jumlah uang di laci tidak valid.';
  end;
  if v_count is null then raise exception 'Hitung dan isi jumlah uang fisik di laci kas sebelum tutup shift.'; end if;
  if v_count < 0 then raise exception 'Jumlah uang di laci tidak boleh negatif.'; end if;

  perform pg_advisory_xact_lock(hashtext('bs_shift_' || v_b));
  select * into s from barber_shifts where barber_id = v_b and closed_at is null order by opened_at desc limit 1 for update;
  if not found then raise exception 'Belum ada shift yang dibuka.'; end if;
  v_min := greatest(0, round(extract(epoch from (now() - s.opened_at)) / 60))::int;
  v_sum := shift_cash_summary(s.id);
  v_expected := coalesce(s.opening_cash, 0) + (v_sum->>'cash_sales')::numeric;
  update barber_shifts set closed_at = now(), duration_minutes = v_min,
         close_lat = nullif(payload->>'lat', '')::numeric, close_lng = nullif(payload->>'lng', '')::numeric,
         close_acc = nullif(payload->>'acc', '')::numeric,
         close_note = left(trim(coalesce(payload->>'note', '')), 200), closed_by = auth.uid(),
         closing_cash = v_count, expected_cash = v_expected, cash_diff = v_count - v_expected
   where id = s.id;
  select name into v_name from barbers where id = v_b;
  perform log_activity('SHIFT_CLOSE', 'Tutup shift ' || v_name || ' (' || v_min || ' menit, kas ' || v_count ||
    ', seharusnya ' || v_expected || ', selisih ' || (v_count - v_expected) || ')');
  return jsonb_build_object('success', true, 'id', s.id,
    'message', 'Shift ' || v_name || ' ditutup. Durasi kerja ' || (v_min / 60) || ' jam ' || mod(v_min, 60) || ' menit.');
end $$;
revoke all on function shift_close(jsonb) from public, anon;
grant execute on function shift_close(jsonb) to authenticated;

-- Laporan shift. Barber hanya bisa melihat laporan shift-nya sendiri yang SUDAH ditutup
-- (hitung buta). Owner/manager bisa melihat semua shift di cabangnya, termasuk yang masih buka.
create or replace function shift_report(p_id text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s barber_shifts%rowtype; v_role text; v_sum jsonb; v_expected numeric;
begin
  v_role := app_assert(array['owner','manager','admin','barber']);
  select * into s from barber_shifts where id = p_id;
  if not found then raise exception 'Data shift tidak ditemukan.'; end if;
  perform shift_target(s.barber_id);
  if s.closed_at is null and v_role not in ('owner', 'manager') then
    raise exception 'Laporan tersedia setelah shift ditutup.';
  end if;
  v_sum := shift_cash_summary(s.id);
  v_expected := coalesce(s.expected_cash, coalesce(s.opening_cash, 0) + (v_sum->>'cash_sales')::numeric);
  return v_sum || jsonb_build_object(
    'shift_id', s.id, 'barber_id', s.barber_id, 'barber_name', (select name from barbers where id = s.barber_id),
    'branch_id', s.branch_id, 'shift_date', s.shift_date, 'opened_at', s.opened_at, 'closed_at', s.closed_at,
    'duration_minutes', case when s.closed_at is null then round(extract(epoch from (now() - s.opened_at)) / 60)::int else s.duration_minutes end,
    'forgot_close', s.forgot_close, 'close_note', s.close_note,
    'opening_cash', s.opening_cash, 'closing_cash', s.closing_cash,
    'expected_cash', v_expected, 'cash_diff', s.cash_diff,
    'shop_name', coalesce((select value from shop_settings where key = 'shop_name'), 'BarberSync Pro'));
end $$;
revoke all on function shift_report(text) from public, anon;
grant execute on function shift_report(text) to authenticated;

-- Kewajiban shift kini permanen
create or replace function set_shift_required(p_on boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform app_assert(array['owner']);
  raise exception 'Buka shift kini wajib untuk semua staf dan tidak dapat dimatikan.';
end $$;
revoke all on function set_shift_required(boolean) from public, anon;
grant execute on function set_shift_required(boolean) to authenticated;

-- create_transaction: wajib shift terbuka + catat item ke laci shift
do $do$ declare d text;
begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('v_my_shift' in d) > 0 then return; end if;

  -- 1) variabel baru
  if position(E'  v_branch text;\n' in d) = 0 then raise exception 'Anchor deklarasi create_transaction'; end if;
  d := replace(d, E'  v_branch text;\n',
    E'  v_branch text;\n  v_my_shift text; v_first_brb text; v_item_shift text; v_net numeric; v_alloc numeric := 0; v_n int; v_i int := 0;\n');

  -- 2) yang memproses pembayaran wajib terdaftar sebagai staf & sedang buka shift
  if position($a$  perform pg_advisory_xact_lock(hashtext('bs_create_transaction'));$a$ in d) = 0 then raise exception 'Anchor lock create_transaction'; end if;
  d := replace(d, $a$  perform pg_advisory_xact_lock(hashtext('bs_create_transaction'));$a$,
    $b$  perform pg_advisory_xact_lock(hashtext('bs_create_transaction'));
  if not exists (select 1 from barbers where user_id = v_uid) then
    raise exception 'Akun Anda belum terdaftar sebagai staf. Daftarkan akun Anda di menu Data Barber (misalnya sebagai Kasir), lalu buka shift sebelum memproses pembayaran.';
  end if;
  select sh.id into v_my_shift from barber_shifts sh join barbers b on b.id = sh.barber_id
   where b.user_id = v_uid and sh.closed_at is null order by sh.opened_at desc limit 1;
  if v_my_shift is null then
    raise exception 'Anda belum buka shift. Buka shift dan isi modal awal laci kas sebelum memproses pembayaran.';
  end if;$b$);

  -- 3) barber yang melayani wajib sedang buka shift (bukan sekadar pernah buka hari ini)
  if position($a$      if coalesce((select value from shop_settings where key = 'shift_required'), 'true') <> 'false'
         and not exists (select 1 from barber_shifts sh where sh.barber_id = it->>'barber_id'
                          and sh.shift_date = (now() at time zone 'Asia/Jakarta')::date) then
        raise exception '% belum buka shift hari ini. Buka shift dulu sebelum mencatat layanan "%".',
          (select name from barbers where id = it->>'barber_id'), it->>'item_name';
      end if;$a$ in d) = 0 then raise exception 'Anchor cek shift barber create_transaction'; end if;
  d := replace(d, $a$      if coalesce((select value from shop_settings where key = 'shift_required'), 'true') <> 'false'
         and not exists (select 1 from barber_shifts sh where sh.barber_id = it->>'barber_id'
                          and sh.shift_date = (now() at time zone 'Asia/Jakarta')::date) then
        raise exception '% belum buka shift hari ini. Buka shift dulu sebelum mencatat layanan "%".',
          (select name from barbers where id = it->>'barber_id'), it->>'item_name';
      end if;$a$,
    $b$      if open_shift_id(it->>'barber_id') is null then
        raise exception '% belum buka shift (atau shift-nya sudah ditutup). Buka shift dulu sebelum mencatat layanan "%".',
          (select name from barbers where id = it->>'barber_id'), it->>'item_name';
      end if;
      if v_first_brb is null then v_first_brb := it->>'barber_id'; end if;$b$);

  -- 4) catat shift pemroses di transaksi
  if position($a$          v_method, v_cash, v_change, 'paid', v_now, v_branch);$a$ in d) = 0 then raise exception 'Anchor insert transaksi'; end if;
  d := replace(d, $a$  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total,
                           payment_method, cash_received, change_amount, status, created_at, branch_id)$a$,
    $b$  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total,
                           payment_method, cash_received, change_amount, status, created_at, branch_id, shift_id)$b$);
  d := replace(d, $a$          v_method, v_cash, v_change, 'paid', v_now, v_branch);$a$,
                  $b$          v_method, v_cash, v_change, 'paid', v_now, v_branch, v_my_shift);
  v_n := jsonb_array_length(payload->'items');$b$);

  -- 5) item: bagian bersih (setelah diskon total, total per laci = total transaksi) + shift laci
  if position($a$    v_item_id := gen_id('TRXI');$a$ in d) = 0 then raise exception 'Anchor item create_transaction'; end if;
  d := replace(d, $a$    v_item_id := gen_id('TRXI');$a$,
    $b$    v_i := v_i + 1;
    if v_i = v_n then
      v_net := v_total - v_alloc;
    else
      v_net := round(v_itemsub - case when v_sub > 0 then v_order_disc * v_itemsub / v_sub else 0 end);
      v_alloc := v_alloc + v_net;
    end if;
    v_item_shift := case when it->>'item_type' = 'service' then open_shift_id(it->>'barber_id')
                         else coalesce(open_shift_id(v_first_brb), v_my_shift) end;
    v_item_id := gen_id('TRXI');$b$);
  d := replace(d, $a$    insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id,
                                  qty, unit_price, discount, subtotal, commission_amount)
    values (v_item_id, v_trx, it->>'item_type', coalesce(it->>'item_id', ''), coalesce(it->>'item_name', ''),
            coalesce(it->>'barber_id', ''), v_qty, v_price, v_disc, v_itemsub, v_comm);$a$,
    $b$    insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id,
                                  qty, unit_price, discount, subtotal, commission_amount, shift_id, net_amount)
    values (v_item_id, v_trx, it->>'item_type', coalesce(it->>'item_id', ''), coalesce(it->>'item_name', ''),
            coalesce(it->>'barber_id', ''), v_qty, v_price, v_disc, v_itemsub, v_comm, v_item_shift, v_net);$b$);
  if position('v_item_shift, v_net);' in d) = 0 or position('v_branch, v_my_shift);' in d) = 0 then
    raise exception 'Anchor insert item create_transaction';
  end if;
  execute d;
end $do$;
