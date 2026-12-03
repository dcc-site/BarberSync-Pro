-- =========================================================================
-- Tip untuk barber
-- - Kasir mencatat tip (nominal lebih dari pelanggan) saat transaksi, untuk salah satu
--   barber yang melayani di transaksi itu. Tip TIDAK masuk omzet/total/komisi.
-- - Tip dicatat ke shift (laci) barber penerima tip.
-- - Saat tutup shift, barber mengambil SEMUA tip-nya secara tunai dari laci:
--     kas seharusnya = modal awal + penjualan tunai + tip tunai - semua tip
--   (tip QRIS/transfer/debit masuk rekening toko, jadi diganti dengan uang laci).
-- =========================================================================

alter table transactions
  add column if not exists tip_amount numeric not null default 0,
  add column if not exists tip_barber_id text,
  add column if not exists tip_shift_id text;
create index if not exists idx_trx_tip_shift on transactions(tip_shift_id);

-- Ringkasan tip sebuah shift
create or replace function shift_tip_summary(p_shift text) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'tips_count', count(*),
    'tips_total', coalesce(sum(tip_amount), 0),
    'tips_cash', coalesce(sum(tip_amount) filter (where payment_method = 'Tunai'), 0),
    'tips_noncash', coalesce(sum(tip_amount) filter (where payment_method <> 'Tunai'), 0))
  from transactions where tip_shift_id = p_shift and status = 'paid' and tip_amount > 0
$$;
revoke all on function shift_tip_summary(text) from public, anon, authenticated;

-- Ringkasan laci: tambahkan data tip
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
  ) || shift_tip_summary(p_shift)
$$;
revoke all on function shift_cash_summary(text) from public, anon, authenticated;

-- Kas yang seharusnya ada di laci (setelah barber mengambil semua tip-nya).
-- Bila uang laci tidak cukup untuk seluruh tip, barber mengambil semua isi laci (seharusnya 0)
-- dan kekurangannya tercatat sebagai tip belum terbayar (dibayar Owner dari kas toko).
create or replace function shift_expected_cash(p_opening numeric, p_sum jsonb) returns numeric
language sql immutable set search_path = public, pg_temp as $$
  select greatest(0, coalesce(p_opening, 0) + (p_sum->>'cash_sales')::numeric
         + (p_sum->>'tips_cash')::numeric - (p_sum->>'tips_total')::numeric)
$$;
revoke all on function shift_expected_cash(numeric, jsonb) from public, anon, authenticated;

-- Tip yang harus diambil barber sebelum menghitung laci (boleh dilihat saat shift masih buka;
-- ini bukan jumlah kas seharusnya, jadi hitung buta tetap terjaga)
create or replace function shift_pending_tips(p_barber text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_b text; v_shift text;
begin
  v_b := shift_target(p_barber);
  v_shift := open_shift_id(v_b);
  if v_shift is null then return jsonb_build_object('tips_count', 0, 'tips_total', 0); end if;
  return shift_tip_summary(v_shift) - 'tips_cash' - 'tips_noncash';
end $$;
revoke all on function shift_pending_tips(text) from public, anon;
grant execute on function shift_pending_tips(text) to authenticated;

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
  v_expected := shift_expected_cash(s.opening_cash, v_sum);
  update barber_shifts set closed_at = now(), duration_minutes = v_min,
         close_lat = nullif(payload->>'lat', '')::numeric, close_lng = nullif(payload->>'lng', '')::numeric,
         close_acc = nullif(payload->>'acc', '')::numeric,
         close_note = left(trim(coalesce(payload->>'note', '')), 200), closed_by = auth.uid(),
         closing_cash = v_count, expected_cash = v_expected, cash_diff = v_count - v_expected
   where id = s.id;
  select name into v_name from barbers where id = v_b;
  perform log_activity('SHIFT_CLOSE', 'Tutup shift ' || v_name || ' (' || v_min || ' menit, kas ' || v_count ||
    ', seharusnya ' || v_expected || ', selisih ' || (v_count - v_expected) ||
    case when (v_sum->>'tips_total')::numeric > 0 then ', tip diambil ' || (v_sum->>'tips_total') else '' end || ')');
  return jsonb_build_object('success', true, 'id', s.id,
    'message', 'Shift ' || v_name || ' ditutup. Durasi kerja ' || (v_min / 60) || ' jam ' || mod(v_min, 60) || ' menit.');
end $$;
revoke all on function shift_close(jsonb) from public, anon;
grant execute on function shift_close(jsonb) to authenticated;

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
  v_expected := coalesce(s.expected_cash, shift_expected_cash(s.opening_cash, v_sum));
  return v_sum || jsonb_build_object(
    'shift_id', s.id, 'barber_id', s.barber_id, 'barber_name', (select name from barbers where id = s.barber_id),
    'branch_id', s.branch_id, 'shift_date', s.shift_date, 'opened_at', s.opened_at, 'closed_at', s.closed_at,
    'duration_minutes', case when s.closed_at is null then round(extract(epoch from (now() - s.opened_at)) / 60)::int else s.duration_minutes end,
    'forgot_close', s.forgot_close, 'close_note', s.close_note,
    'opening_cash', s.opening_cash, 'closing_cash', s.closing_cash,
    'expected_cash', v_expected, 'cash_diff', s.cash_diff,
    'tips_unpaid', greatest(0, (v_sum->>'tips_total')::numeric - (v_sum->>'tips_cash')::numeric
                               - coalesce(s.opening_cash, 0) - (v_sum->>'cash_sales')::numeric),
    'shop_name', coalesce((select value from shop_settings where key = 'shop_name'), 'BarberSync Pro'));
end $$;
revoke all on function shift_report(text) from public, anon;
grant execute on function shift_report(text) to authenticated;

-- create_transaction: terima tip
do $do$ declare d text;
begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('v_tip' in d) > 0 then return; end if;

  if position(E'  v_branch text;\n' in d) = 0 then raise exception 'Anchor deklarasi create_transaction'; end if;
  d := replace(d, E'  v_branch text;\n', E'  v_branch text;\n  v_tip numeric := 0; v_tip_brb text; v_tip_shift text;\n');

  -- validasi tip + uang diterima (tip tidak termasuk total/omzet)
  if position($a$  v_method := coalesce(nullif(payload->>'payment_method', ''), 'Tunai');
  if v_method = 'Tunai' then
    v_cash := coalesce(nullif(payload->>'cash_received', '')::numeric, 0);
    if v_cash < v_total then
      raise exception 'Nominal uang tunai diterima kurang dari total tagihan.';
    end if;
    v_change := v_cash - v_total;
  else
    v_cash := v_total;
    v_change := 0;
  end if;$a$ in d) = 0 then raise exception 'Anchor pembayaran create_transaction'; end if;
  d := replace(d, $a$  v_method := coalesce(nullif(payload->>'payment_method', ''), 'Tunai');
  if v_method = 'Tunai' then
    v_cash := coalesce(nullif(payload->>'cash_received', '')::numeric, 0);
    if v_cash < v_total then
      raise exception 'Nominal uang tunai diterima kurang dari total tagihan.';
    end if;
    v_change := v_cash - v_total;
  else
    v_cash := v_total;
    v_change := 0;
  end if;$a$, $b$  begin
    v_tip := coalesce(nullif(trim(coalesce(payload->>'tip_amount', '')), '')::numeric, 0);
  exception when others then raise exception 'Nominal tip tidak valid.';
  end;
  if v_tip < 0 then raise exception 'Nominal tip tidak boleh negatif.'; end if;
  if v_tip > 0 then
    v_tip_brb := coalesce(nullif(payload->>'tip_barber_id', ''), v_first_brb);
    if v_tip_brb is null then
      raise exception 'Tip hanya bisa dicatat untuk transaksi yang berisi layanan barber.';
    end if;
    if not exists (select 1 from jsonb_array_elements(payload->'items') i
                    where i.value->>'item_type' = 'service' and i.value->>'barber_id' = v_tip_brb) then
      raise exception 'Penerima tip harus barber yang melayani di transaksi ini.';
    end if;
    v_tip_shift := open_shift_id(v_tip_brb);
  end if;

  v_method := coalesce(nullif(payload->>'payment_method', ''), 'Tunai');
  if v_method = 'Tunai' then
    v_cash := coalesce(nullif(payload->>'cash_received', '')::numeric, 0);
    if v_cash < v_total + v_tip then
      raise exception 'Nominal uang tunai diterima kurang dari total tagihan%.', case when v_tip > 0 then ' + tip' else '' end;
    end if;
    v_change := v_cash - v_total - v_tip;
  else
    v_cash := v_total + v_tip;
    v_change := 0;
  end if;$b$);

  if position($a$          v_method, v_cash, v_change, 'paid', v_now, v_branch, v_my_shift);$a$ in d) = 0 then raise exception 'Anchor insert transaksi'; end if;
  d := replace(d, $a$payment_method, cash_received, change_amount, status, created_at, branch_id, shift_id)$a$,
                  $b$payment_method, cash_received, change_amount, status, created_at, branch_id, shift_id,
                           tip_amount, tip_barber_id, tip_shift_id)$b$);
  d := replace(d, $a$          v_method, v_cash, v_change, 'paid', v_now, v_branch, v_my_shift);$a$,
                  $b$          v_method, v_cash, v_change, 'paid', v_now, v_branch, v_my_shift,
          v_tip, v_tip_brb, v_tip_shift);$b$);

  if position($a$'status', 'paid', 'created_at', v_now, 'branch_id', v_branch),$a$ in d) = 0 then raise exception 'Anchor hasil create_transaction'; end if;
  d := replace(d, $a$'status', 'paid', 'created_at', v_now, 'branch_id', v_branch),$a$,
                  $b$'status', 'paid', 'created_at', v_now, 'branch_id', v_branch,
      'tip_amount', v_tip, 'tip_barber_id', v_tip_brb),$b$);
  d := replace(d, $a$'Membuat transaksi ' || v_inv || ' senilai ' || v_total);$a$,
                  $b$'Membuat transaksi ' || v_inv || ' senilai ' || v_total ||
      case when v_tip > 0 then ' (tip ' || v_tip || ')' else '' end);$b$);
  if position('v_tip, v_tip_brb, v_tip_shift);' in d) = 0 then raise exception 'Anchor kolom tip create_transaction'; end if;
  execute d;
end $do$;
