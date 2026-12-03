create or replace function create_transaction(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  it jsonb;
  r record;
  prod products%rowtype;
  brb barbers%rowtype;
  cust customers%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_gross numeric;
  v_sub numeric := 0; v_order_disc numeric; v_total numeric;
  v_method text; v_cash numeric; v_change numeric;
  v_inv text; v_trx text; v_today text; v_count int;
  v_itemsub numeric; v_comm numeric; v_item_id text; v_items jsonb := '[]'::jsonb;
  v_new_stock int; v_now text := now_wib();
  v_per numeric; v_earn numeric; v_rate numeric;
  v_redeem_rp numeric; v_redeemed numeric; v_earned numeric;
begin
  perform app_assert(array['owner','manager','admin','barber']);

  if payload is null or jsonb_typeof(payload->'items') is distinct from 'array'
     or jsonb_array_length(payload->'items') = 0 then
    raise exception 'Keranjang belanja masih kosong.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_create_transaction'));

  for it in select value from jsonb_array_elements(payload->'items') loop
    v_qty := nullif(it->>'qty', '')::numeric;
    v_price := nullif(it->>'unit_price', '')::numeric;
    v_disc := coalesce(nullif(it->>'discount', '')::numeric, 0);

    if v_qty is null or v_qty <= 0 then
      raise exception 'Jumlah item "%" harus lebih dari 0.', it->>'item_name';
    end if;
    if v_price is null or v_price < 0 then
      raise exception 'Harga item "%" tidak valid.', it->>'item_name';
    end if;
    if v_disc < 0 then
      raise exception 'Diskon item "%" tidak boleh negatif.', it->>'item_name';
    end if;
    v_gross := v_price * v_qty;
    if v_disc > v_gross then
      raise exception 'Diskon item "%" tidak boleh melebihi harga item.', it->>'item_name';
    end if;

    if it->>'item_type' = 'service' then
      if coalesce(it->>'barber_id', '') = '' or not exists (select 1 from barbers where id = it->>'barber_id') then
        raise exception 'Wajib memilih Barber yang melayani untuk layanan "%".', it->>'item_name';
      end if;
    elsif it->>'item_type' = 'product' then
      if not exists (select 1 from products where id = it->>'item_id') then
        raise exception 'Produk "%" tidak ditemukan di database.', it->>'item_name';
      end if;
    else
      raise exception 'Tipe item tidak dikenali.';
    end if;

    v_sub := v_sub + (v_gross - v_disc);
  end loop;

  for r in
    select i.value->>'item_id' as pid, sum((i.value->>'qty')::numeric) as q
    from jsonb_array_elements(payload->'items') i
    where i.value->>'item_type' = 'product'
    group by 1
  loop
    select * into prod from products where id = r.pid for update;
    if r.q > prod.stock then
      raise exception 'Stok produk "%" tidak mencukupi (tersisa %).', prod.name, prod.stock;
    end if;
  end loop;

  v_order_disc := coalesce(nullif(payload->>'discount_total', '')::numeric, 0);
  if v_order_disc < 0 then raise exception 'Diskon total tidak boleh negatif.'; end if;
  if v_order_disc > v_sub then raise exception 'Diskon total tidak boleh melebihi subtotal transaksi.'; end if;
  v_total := v_sub - v_order_disc;

  v_method := coalesce(nullif(payload->>'payment_method', ''), 'Tunai');
  if v_method = 'Tunai' then
    v_cash := coalesce(nullif(payload->>'cash_received', '')::numeric, 0);
    if v_cash < v_total then
      raise exception 'Nominal uang tunai diterima kurang dari total tagihan.';
    end if;
    v_change := v_cash - v_total;
  else
    v_cash := v_total;
    v_change := 0;
  end if;

  v_today := to_char(now() at time zone 'Asia/Jakarta', 'YYYYMMDD');
  select count(*) into v_count from transactions where invoice_no like 'INV-' || v_today || '-%';
  v_inv := 'INV-' || v_today || '-' || lpad((v_count + 1)::text, 4, '0');
  v_trx := gen_id('TRX');

  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total,
                           payment_method, cash_received, change_amount, status, created_at)
  values (v_trx, v_inv, coalesce(payload->>'customer_id', ''), v_uid, v_sub, v_order_disc, v_total,
          v_method, v_cash, v_change, 'paid', v_now);

  for it in select value from jsonb_array_elements(payload->'items') loop
    v_qty := (it->>'qty')::numeric;
    v_price := (it->>'unit_price')::numeric;
    v_disc := coalesce(nullif(it->>'discount', '')::numeric, 0);
    v_itemsub := v_price * v_qty - v_disc;
    v_comm := 0;

    if it->>'item_type' = 'service' then
      select * into brb from barbers where id = it->>'barber_id';
      if brb.commission_type = 'percent' then
        v_comm := round(v_itemsub * brb.commission_value / 100);
      else
        v_comm := brb.commission_value * v_qty;
      end if;
    end if;

    v_item_id := gen_id('TRXI');
    insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id,
                                  qty, unit_price, discount, subtotal, commission_amount)
    values (v_item_id, v_trx, it->>'item_type', coalesce(it->>'item_id', ''), coalesce(it->>'item_name', ''),
            coalesce(it->>'barber_id', ''), v_qty, v_price, v_disc, v_itemsub, v_comm);

    v_items := v_items || jsonb_build_object(
      'id', v_item_id, 'transaction_id', v_trx, 'item_type', it->>'item_type',
      'item_id', it->>'item_id', 'item_name', it->>'item_name',
      'barber_id', coalesce(it->>'barber_id', ''), 'qty', v_qty, 'unit_price', v_price,
      'discount', v_disc, 'subtotal', v_itemsub, 'commission_amount', v_comm);

    if it->>'item_type' = 'product' then
      update products set stock = stock - v_qty where id = it->>'item_id' returning stock into v_new_stock;
      insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes, created_at)
      values (gen_id('STK'), it->>'item_id', 'sale', -v_qty, v_new_stock, v_inv,
              'Penjualan POS (' || v_inv || ')', v_now);
    end if;
  end loop;

  if coalesce(payload->>'customer_id', '') <> '' then
    select * into cust from customers where id = payload->>'customer_id' for update;
    if found then
      v_per  := coalesce(nullif((select value from shop_settings where key = 'loyalty_points_per_amount'), '')::numeric, 10000);
      v_earn := coalesce(nullif((select value from shop_settings where key = 'loyalty_points_earned'), '')::numeric, 10);
      v_rate := coalesce(nullif((select value from shop_settings where key = 'loyalty_redemption_rate'), '')::numeric, 1000);
      v_redeem_rp := coalesce(nullif(payload->>'redeem_points_rp', '')::numeric, 0);
      v_redeemed := case when v_redeem_rp > 0 and v_rate > 0 then round(v_redeem_rp / v_rate) else 0 end;
      v_earned := case when v_per > 0 then floor(v_total / v_per) * v_earn else 0 end;
      if v_redeemed > cust.loyalty_points then
        raise exception 'Poin pelanggan tidak mencukupi untuk penukaran.';
      end if;
      update customers
         set total_visits = total_visits + 1,
             loyalty_points = greatest(0, loyalty_points - v_redeemed + v_earned)
       where id = cust.id;
    end if;
  end if;

  if coalesce(payload->>'appointment_id', '') <> '' then
    update appointments set status = 'done' where id = payload->>'appointment_id';
  end if;

  perform log_activity('CREATE_TRANSACTION', 'Membuat transaksi ' || v_inv || ' senilai ' || v_total);

  return jsonb_build_object(
    'transaction', jsonb_build_object(
      'id', v_trx, 'invoice_no', v_inv, 'customer_id', coalesce(payload->>'customer_id', ''),
      'cashier_id', v_uid, 'subtotal', v_sub, 'discount_total', v_order_disc, 'total', v_total,
      'payment_method', v_method, 'cash_received', v_cash, 'change_amount', v_change,
      'status', 'paid', 'created_at', v_now),
    'items', v_items);
end $$;

create or replace function void_transaction(p_id text, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t transactions%rowtype; it record; v_new int; v_now text := now_wib();
begin
  perform app_assert(array['owner','manager']);
  perform pg_advisory_xact_lock(hashtext('bs_void'));
  select * into t from transactions where id = p_id for update;
  if not found then raise exception 'Data transaksi tidak ditemukan.'; end if;
  if t.status = 'void' then raise exception 'Transaksi ini sudah dibatalkan (void) sebelumnya.'; end if;

  update transactions set status = 'void' where id = p_id;

  for it in select * from transaction_items where transaction_id = p_id and item_type = 'product' loop
    update products set stock = stock + it.qty where id = it.item_id returning stock into v_new;
    if found then
      insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes, created_at)
      values (gen_id('STK'), it.item_id, 'void_return', it.qty, v_new, t.invoice_no,
              'Void transaksi ' || t.invoice_no || case when coalesce(p_reason, '') <> '' then ': ' || p_reason else '' end,
              v_now);
    end if;
  end loop;

  perform log_activity('VOID_TRANSACTION', 'Membatalkan transaksi ' || t.invoice_no ||
                       case when coalesce(p_reason, '') <> '' then ': ' || p_reason else '' end);
  return jsonb_build_object('success', true, 'message', 'Transaksi ' || t.invoice_no || ' berhasil dibatalkan (void).');
end $$;
