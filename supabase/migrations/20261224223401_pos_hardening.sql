-- Kasir (hasil audit):
-- * client_ref: satu pembayaran hanya tersimpan sekali walau dikirim ulang karena koneksi putus.
-- * pos_check_payload(): harga, layanan, produk, pelanggan, booking, poin, dan batas diskon diperiksa di database.
-- * check_transaction(): memeriksa tanpa menyimpan, dipakai sebelum QRIS ditampilkan.
-- * void_transaction: mengembalikan poin, kunjungan, dan booking; memberi tahu bila shift tunainya sudah ditutup.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

alter table transactions add column client_ref text, add column appointment_id text;
create unique index transactions_client_ref_key on transactions (tenant_id, client_ref);

create function rupiah(n numeric) returns text
language sql immutable set search_path to 'public', 'pg_temp' as $f$
  select 'Rp ' || replace(to_char(round(coalesce(n, 0)), 'FM999,999,999,999,990'), ',', '.')
$f$;
alter function rupiah(numeric) owner to barbersync_app;
revoke all on function rupiah(numeric) from public, anon, authenticated;

create function pos_check_payload(payload jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare
  it jsonb; v_items jsonb := '[]'::jsonb; srv services%rowtype; prd products%rowtype; apt appointments%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_gross numeric := 0; v_cut numeric := 0; v_max text; v_role text;
  v_book boolean := false; v_real numeric; v_rate numeric;
  v_order numeric := coalesce(nullif(payload->>'discount_total', '')::numeric, 0);
  v_redeem numeric := coalesce(nullif(payload->>'redeem_points_rp', '')::numeric, 0);
begin
  if coalesce(nullif(payload->>'payment_method', ''), 'Tunai') not in ('Tunai', 'QRIS', 'Transfer', 'Debit') then
    raise exception 'Metode pembayaran tidak dikenali.';
  end if;
  if coalesce(payload->>'customer_id', '') <> '' and not exists (select 1 from customers where id = payload->>'customer_id') then
    raise exception 'Data pelanggan tidak ditemukan. Pilih ulang pelanggannya.';
  end if;
  if coalesce(payload->>'appointment_id', '') <> '' then
    select * into apt from appointments where id = payload->>'appointment_id' for update;
    if not found then raise exception 'Data booking tidak ditemukan.'; end if;
    if apt.status in ('done', 'cancelled', 'skipped') then
      raise exception 'Booking ini sudah %. Muat ulang data lalu periksa Riwayat Transaksi.',
        case apt.status when 'done' then 'selesai' when 'cancelled' then 'dibatalkan' else 'dilewati' end;
    end if;
  end if;

  for it in select value from jsonb_array_elements(payload->'items') loop
    v_qty := (it->>'qty')::numeric; v_price := (it->>'unit_price')::numeric;
    v_disc := coalesce(nullif(it->>'discount', '')::numeric, 0);
    if v_qty <> trunc(v_qty) then raise exception 'Jumlah item "%" harus bilangan bulat.', it->>'item_name'; end if;
    if it->>'item_type' = 'service' then
      select * into srv from services where id = it->>'item_id';
      if not found then raise exception 'Layanan "%" tidak ditemukan di database.', it->>'item_name'; end if;
      -- layanan yang sudah dibooking tetap bisa dibayar walau kemudian dinonaktifkan
      if not coalesce(srv.is_active, true) and srv.id is distinct from apt.service_id then
        raise exception 'Layanan "%" sudah tidak aktif.', srv.name;
      end if;
      if exists (select 1 from barbers where id = it->>'barber_id' and staff_role = 'cashier') then
        raise exception 'Layanan "%" harus dikerjakan barber, bukan kasir.', srv.name;
      end if;
      v_real := srv.price;
      if srv.id = apt.service_id and apt.price is not null and not v_book then
        v_book := true; -- harga booking sudah dijanjikan ke pelanggan, bukan diskon dari kasir
        v_cut := v_cut - least(v_disc, greatest(0, srv.price - apt.price));
        if v_price = apt.price then v_real := apt.price; end if;
      end if;
      it := it || jsonb_build_object('item_name', srv.name);
    else
      select * into prd from products where id = it->>'item_id';
      if not coalesce(prd.is_active, true) then raise exception 'Produk "%" sudah tidak aktif.', prd.name; end if;
      v_real := prd.sell_price;
      it := it || jsonb_build_object('item_name', prd.name);
    end if;
    if v_price is distinct from v_real then
      raise exception 'Harga "%" sudah berubah menjadi %. Muat ulang data lalu periksa keranjang.', it->>'item_name', rupiah(v_real);
    end if;
    v_gross := v_gross + v_price * v_qty;
    v_cut := v_cut + v_disc;
    v_items := v_items || jsonb_build_array(it);
  end loop;

  if v_redeem < 0 then raise exception 'Nilai tukar poin tidak valid.'; end if;
  if v_redeem > 0 then
    if coalesce(payload->>'customer_id', '') = '' then raise exception 'Pilih pelanggan sebelum menukar poin.'; end if;
    v_rate := coalesce(nullif((select value from shop_settings where key = 'loyalty_redemption_rate'), '')::numeric, 1000);
    if v_rate <= 0 or mod(v_redeem, v_rate) <> 0 then
      raise exception 'Poin hanya bisa ditukar dalam poin utuh (1 poin = %).', rupiah(v_rate);
    end if;
    if v_redeem > v_order then raise exception 'Nilai tukar poin melebihi potongan di transaksi ini.'; end if;
  end if;

  v_cut := v_cut + v_order - v_redeem;
  v_role := (select role from profiles where id = auth.uid());
  if v_role in ('admin', 'barber') then
    v_max := (select value from shop_settings where key = 'pos_discount_max_' || v_role);
    if v_max ~ '^[0-9]{1,3}$' and v_cut > v_gross * v_max::numeric / 100 + 1 then
      raise exception 'Diskon melebihi batas untuk % (maksimal % persen = %). Minta Owner atau Manajer yang memproses.',
        case v_role when 'admin' then 'Kasir' else 'Barber' end, v_max, rupiah(floor(v_gross * v_max::numeric / 100));
    end if;
  end if;

  return payload || jsonb_build_object('items', v_items, 'discount_given', v_cut);
end $f$;
alter function pos_check_payload(jsonb) owner to barbersync_app;
revoke all on function pos_check_payload(jsonb) from public, anon, authenticated;

select pg_temp.tambal('public.create_transaction(jsonb)',
$a$  perform pg_advisory_xact_lock(hashtext('bs_create_transaction:' || coalesce(current_tenant_id(), default_tenant_id())));
$a$, $b$  perform pg_advisory_xact_lock(hashtext('bs_create_transaction:' || coalesce(current_tenant_id(), default_tenant_id())));
  -- pembayaran yang sama dikirim ulang (koneksi putus setelah tersimpan): kembalikan yang sudah ada
  if coalesce(payload->>'client_ref', '') <> '' then
    select id into v_trx from transactions where client_ref = payload->>'client_ref' and cashier_id = v_uid;
    if found then
      return jsonb_build_object('duplicate', true,
        'transaction', (select to_jsonb(t) from transactions t where t.id = v_trx),
        'items', (select coalesce(jsonb_agg(to_jsonb(i) order by i.id), '[]'::jsonb) from transaction_items i where i.transaction_id = v_trx));
    end if;
  end if;
$b$);
select pg_temp.tambal('public.create_transaction(jsonb)',
$a$  for r in
    select i.value->>'item_id' as pid$a$, $b$  payload := pos_check_payload(payload);

  for r in
    select i.value->>'item_id' as pid$b$);
select pg_temp.tambal('public.create_transaction(jsonb)',
$a$  v_n := jsonb_array_length(payload->'items');
$a$, $b$  update transactions set client_ref = nullif(payload->>'client_ref', ''), appointment_id = nullif(payload->>'appointment_id', '')
   where id = v_trx;
  v_n := jsonb_array_length(payload->'items');
$b$);
select pg_temp.tambal('public.create_transaction(jsonb)',
$a$      case when v_tip > 0 then ' (tip ' || v_tip || ')' else '' end);$a$,
$b$      case when v_tip > 0 then ' (tip ' || v_tip || ')' else '' end ||
      case when (payload->>'discount_given')::numeric > 0 then ' (diskon ' || rupiah((payload->>'discount_given')::numeric) || ')' else '' end ||
      case when v_redeemed > 0 then ' (tukar ' || v_redeemed || ' poin)' else '' end);$b$);

-- Memeriksa dengan aturan yang persis sama, lalu membatalkan semua penyimpanannya.
create function check_transaction(payload jsonb) returns jsonb
language plpgsql set search_path to 'public', 'pg_temp' as $f$
declare r jsonb; t jsonb;
begin
  begin
    r := create_transaction(payload);
    if (r->>'duplicate')::boolean then return r; end if;
    raise exception 'periksa saja' using errcode = 'BS001';
  exception when sqlstate 'BS001' then null;
  end;
  t := r->'transaction';
  return jsonb_build_object('ok', true,
    'due', (t->>'total')::numeric + (t->>'tip_amount')::numeric - (t->>'dp_amount')::numeric);
end $f$;
alter function check_transaction(jsonb) owner to barbersync_app;
revoke all on function check_transaction(jsonb) from public, anon;
grant execute on function check_transaction(jsonb) to authenticated;

select pg_temp.tambal('public.void_transaction(text,text)', $a$v_now text := now_wib();
begin$a$, $b$v_now text := now_wib(); v_apt text; v_note text := ''; v_shift text;
begin$b$);
select pg_temp.tambal('public.void_transaction(text,text)',
$a$    update appointments set dp_status = 'paid' where id = t.dp_appointment_id and dp_status = 'used';
  end if;
$a$, $b$    update appointments set dp_status = 'paid' where id = t.dp_appointment_id and dp_status = 'used';
  end if;
  -- booking dibuka lagi agar bisa dibayar ulang (yang sudah lewat hanya bila ada DP)
  update appointments set status = case when type = 'booking' then 'confirmed' else 'in_progress' end
   where id = coalesce(t.appointment_id, t.dp_appointment_id) and status = 'done'
     and (appointment_date >= today_wib()::date or t.dp_amount > 0)
  returning id into v_apt;
  if v_apt is not null then v_note := v_note || ' Booking-nya dibuka lagi.'; end if;
  if coalesce(t.customer_id, '') <> '' then
    update customers set total_visits = greatest(0, total_visits - 1),
           loyalty_points = greatest(0, loyalty_points + coalesce(t.points_redeemed, 0) - coalesce(t.points_earned, 0))
     where id = t.customer_id;
    if found and coalesce(t.points_redeemed, 0) + coalesce(t.points_earned, 0) > 0 then v_note := v_note || ' Poin pelanggan dikembalikan.'; end if;
  end if;
  if t.payment_method = 'Tunai' then
    select string_agg(distinct b.name, ', ') into v_shift from barber_shifts s join barbers b on b.id = s.barber_id
     where s.closed_at is not null and s.id in (select shift_id from transaction_items where transaction_id = p_id);
    if v_shift is not null then
      v_note := v_note || ' Shift ' || v_shift || ' sudah ditutup, jadi hitungan laci kasnya tidak berubah.';
    end if;
  end if;
$b$);
select pg_temp.tambal('public.void_transaction(text,text)', $a$' berhasil dibatalkan (void).');$a$, $b$' berhasil dibatalkan (void).' || v_note);$b$);
