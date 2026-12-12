-- Poin loyalitas di struk: transaksi menyimpan poin didapat, poin ditukar, dan sisa poin pelanggan
-- setelah transaksi (null bila tanpa pelanggan terdaftar), sehingga cetak ulang struk tetap akurat.

alter table transactions
  add column if not exists points_earned numeric,
  add column if not exists points_redeemed numeric,
  add column if not exists points_balance numeric;

CREATE OR REPLACE FUNCTION public.create_transaction(payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  v_redeem_rp numeric; v_redeemed numeric; v_earned numeric; v_balance numeric;
  v_branch text;
  v_tip numeric := 0; v_tip_brb text; v_tip_shift text;
  v_tips jsonb := '[]'::jsonb; tp jsonb; v_tp_amt numeric;
  v_my_shift text; v_first_brb text; v_item_shift text; v_net numeric; v_alloc numeric := 0; v_n int; v_i int := 0;
  v_gross_item numeric; v_net_item numeric; v_comm_full numeric; v_comm_disc numeric; v_min_comm numeric;
  v_dp numeric := 0; v_apt appointments%rowtype; v_dp_shift text;
begin
  perform app_assert(array['owner','manager','admin','barber']);
  perform require_module('pos');

  if payload is null or jsonb_typeof(payload->'items') is distinct from 'array'
     or jsonb_array_length(payload->'items') = 0 then
    raise exception 'Keranjang belanja masih kosong.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_create_transaction:' || coalesce(current_tenant_id(), default_tenant_id())));
  if not exists (select 1 from barbers where user_id = v_uid) then
    raise exception 'Akun Anda belum terdaftar sebagai staf. Daftarkan akun Anda di menu Data Barber (misalnya sebagai Kasir), lalu buka shift sebelum memproses pembayaran.';
  end if;
  select sh.id into v_my_shift from barber_shifts sh join barbers b on b.id = sh.barber_id
   where b.user_id = v_uid and sh.closed_at is null order by sh.opened_at desc limit 1;
  if v_my_shift is null then
    raise exception 'Anda belum buka shift. Buka shift dan isi modal awal laci kas sebelum memproses pembayaran.';
  end if;
  if (select role from profiles where id = v_uid) = 'owner' then
    v_branch := nullif(payload->>'branch_id', '');
  else
    v_branch := coalesce((select sh_b.branch_id from barber_shifts sh_b where sh_b.id = v_my_shift), my_work_branch());
    if v_branch is null and exists (select 1 from branches where is_active) then
      raise exception 'Akun Anda belum ditugaskan ke cabang. Hubungi Owner untuk mengatur penugasan cabang sebelum membuat transaksi.';
    end if;
  end if;
  if v_branch is not null and not exists (select 1 from branches where id = v_branch and is_active) then
    raise exception 'Cabang tidak ditemukan atau tidak aktif.';
  end if;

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
      if open_shift_id(it->>'barber_id') is null then
        raise exception '% belum buka shift (atau shift-nya sudah ditutup). Buka shift dulu sebelum mencatat layanan "%".',
          (select name from barbers where id = it->>'barber_id'), it->>'item_name';
      end if;
      if v_first_brb is null then v_first_brb := it->>'barber_id'; end if;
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

  if jsonb_typeof(payload->'tips') = 'array' and jsonb_array_length(payload->'tips') > 0 then
    for tp in select value from jsonb_array_elements(payload->'tips') loop
      begin
        v_tp_amt := coalesce(nullif(trim(coalesce(tp->>'amount', '')), '')::numeric, 0);
      exception when others then raise exception 'Nominal tip tidak valid.';
      end;
      if v_tp_amt < 0 then raise exception 'Nominal tip tidak boleh negatif.'; end if;
      if v_tp_amt > 0 then
        v_tips := v_tips || jsonb_build_array(jsonb_build_object('barber_id', coalesce(tp->>'barber_id', ''), 'amount', round(v_tp_amt)));
      end if;
    end loop;
  else
    begin
      v_tip := coalesce(nullif(trim(coalesce(payload->>'tip_amount', '')), '')::numeric, 0);
    exception when others then raise exception 'Nominal tip tidak valid.';
    end;
    if v_tip < 0 then raise exception 'Nominal tip tidak boleh negatif.'; end if;
    if v_tip > 0 then
      v_tips := jsonb_build_array(jsonb_build_object('barber_id', coalesce(nullif(payload->>'tip_barber_id', ''), v_first_brb, ''), 'amount', v_tip));
    end if;
  end if;
  v_tip := 0;
  for tp in select value from jsonb_array_elements(v_tips) loop
    if tp->>'barber_id' = '' then
      raise exception 'Tip hanya bisa dicatat untuk transaksi yang berisi layanan barber.';
    end if;
    if not exists (select 1 from jsonb_array_elements(payload->'items') i
                    where i.value->>'item_type' = 'service' and i.value->>'barber_id' = tp->>'barber_id') then
      raise exception 'Penerima tip harus barber yang melayani di transaksi ini.';
    end if;
    v_tip := v_tip + (tp->>'amount')::numeric;
  end loop;
  if (select count(distinct x->>'barber_id') from jsonb_array_elements(v_tips) x) < jsonb_array_length(v_tips) then
    raise exception 'Satu barber hanya boleh menerima satu tip per transaksi.';
  end if;
  select coalesce(jsonb_agg(x || jsonb_build_object('shift_id', open_shift_id(x->>'barber_id'))), '[]'::jsonb)
    into v_tips from jsonb_array_elements(v_tips) x;
  if jsonb_array_length(v_tips) > 0 then
    v_tip_brb := v_tips->0->>'barber_id';
    v_tip_shift := v_tips->0->>'shift_id';
  end if;

  -- DP booking yang sudah dibayar dipotong dari tagihan (pendapatan tetap dihitung penuh)
  if coalesce(payload->>'appointment_id', '') <> '' then
    select * into v_apt from appointments where id = payload->>'appointment_id' for update;
    if found and v_apt.dp_status = 'paid' then
      v_dp := least(coalesce(v_apt.dp_amount, 0), v_total);
    end if;
  end if;

  v_method := coalesce(nullif(payload->>'payment_method', ''), 'Tunai');
  if v_method = 'Tunai' then
    v_cash := coalesce(nullif(payload->>'cash_received', '')::numeric, 0);
    if v_cash < v_total + v_tip - v_dp then
      raise exception 'Nominal uang tunai diterima kurang dari total tagihan%.', case when v_tip > 0 then ' + tip' else '' end ||
        case when v_dp > 0 then ' (setelah dipotong DP)' else '' end;
    end if;
    v_change := v_cash - v_total - v_tip + v_dp;
  else
    v_cash := v_total + v_tip - v_dp;
    v_change := 0;
  end if;

  v_today := to_char(now() at time zone 'Asia/Jakarta', 'YYYYMMDD');
  select coalesce(max(substr(invoice_no, 14)::int), 0) into v_count from transactions
   where tenant_id = coalesce(current_tenant_id(), default_tenant_id()) and invoice_no ~ ('^INV-' || v_today || '-[0-9]{1,9}$');
  v_inv := 'INV-' || v_today || '-' || lpad((v_count + 1)::text, greatest(4, length((v_count + 1)::text)), '0');
  v_trx := gen_id('TRX');

  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total,
                           payment_method, cash_received, change_amount, status, created_at, branch_id, shift_id,
                           tip_amount, tip_barber_id, tip_shift_id, tips, dp_amount, dp_appointment_id)
  values (v_trx, v_inv, coalesce(payload->>'customer_id', ''), v_uid, v_sub, v_order_disc, v_total,
          v_method, v_cash, v_change, 'paid', v_now, v_branch, v_my_shift,
          v_tip, v_tip_brb, v_tip_shift, v_tips, v_dp, case when v_dp > 0 then v_apt.id end);
  v_n := jsonb_array_length(payload->'items');

  for it in select value from jsonb_array_elements(payload->'items') loop
    v_qty := (it->>'qty')::numeric;
    v_price := (it->>'unit_price')::numeric;
    v_disc := coalesce(nullif(it->>'discount', '')::numeric, 0);
    v_itemsub := v_price * v_qty - v_disc;
    v_comm := 0;

    if it->>'item_type' = 'service' then
      select * into brb from barbers where id = it->>'barber_id';
      -- harga bersih layanan: setelah diskon item dan bagian proporsional diskon total / tukar poin
      v_gross_item := v_price * v_qty;
      v_net_item := v_itemsub - case when v_sub > 0 then v_order_disc * v_itemsub / v_sub else 0 end;
      if v_net_item < 0 then v_net_item := 0; end if;
      if brb.commission_type = 'percent' then
        v_comm_full := round(v_gross_item * brb.commission_value / 100);
        v_comm_disc := round(v_net_item * brb.commission_value / 100);
      else
        v_comm_full := brb.commission_value * v_qty;
        v_comm_disc := case when v_gross_item > 0 then round(brb.commission_value * v_qty * v_net_item / v_gross_item) else v_comm_full end;
      end if;
      if v_comm_disc < v_comm_full then
        -- ada diskon: komisi minimal Rp10.000 per layanan, tapi tidak melebihi komisi tanpa diskon
        v_min_comm := coalesce(nullif((select value from shop_settings where key = 'commission_min_per_service'), '')::numeric, 10000) * v_qty;
        v_comm := greatest(v_comm_disc, least(v_min_comm, v_comm_full));
      else
        v_comm := v_comm_full;
      end if;
    end if;

    v_i := v_i + 1;
    if v_i = v_n then
      v_net := v_total - v_alloc;
    else
      v_net := round(v_itemsub - case when v_sub > 0 then v_order_disc * v_itemsub / v_sub else 0 end);
      v_alloc := v_alloc + v_net;
    end if;
    v_item_shift := case when it->>'item_type' = 'service' then open_shift_id(it->>'barber_id')
                         else coalesce(open_shift_id(v_first_brb), v_my_shift) end;
    v_item_id := gen_id('TRXI');
    insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id,
                                  qty, unit_price, discount, subtotal, commission_amount, shift_id, net_amount)
    values (v_item_id, v_trx, it->>'item_type', coalesce(it->>'item_id', ''), coalesce(it->>'item_name', ''),
            coalesce(it->>'barber_id', ''), v_qty, v_price, v_disc, v_itemsub, v_comm, v_item_shift, v_net);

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
      if not plan_has('loyalty') then
        if v_redeem_rp > 0 then perform plan_assert('loyalty'); end if;
        v_earn := 0;
      end if;
      v_redeemed := case when v_redeem_rp > 0 and v_rate > 0 then round(v_redeem_rp / v_rate) else 0 end;
      v_earned := case when v_per > 0 then floor(v_total / v_per) * v_earn else 0 end;
      if v_redeemed > cust.loyalty_points then
        raise exception 'Poin pelanggan tidak mencukupi untuk penukaran.';
      end if;
      update customers
         set total_visits = total_visits + 1,
             loyalty_points = greatest(0, loyalty_points - v_redeemed + v_earned)
       where id = cust.id
       returning loyalty_points into v_balance;
      -- dicatat di transaksi agar struk (termasuk cetak ulang) menampilkan poin saat itu
      update transactions set points_earned = v_earned, points_redeemed = v_redeemed, points_balance = v_balance
       where id = v_trx;
    end if;
  end if;

  if coalesce(payload->>'appointment_id', '') <> '' then
    update appointments set status = 'done' where id = payload->>'appointment_id';
  end if;
  if v_dp > 0 then
    -- DP mengurangi uang tunai yang masuk ke laci shift barber yang melayani booking ini
    select ti.shift_id into v_dp_shift from transaction_items ti
     where ti.transaction_id = v_trx and ti.item_type = 'service' and ti.shift_id is not null
     order by (ti.barber_id = v_apt.barber_id) desc, ti.id limit 1;
    update transactions set dp_shift_id = coalesce(v_dp_shift, v_my_shift) where id = v_trx;
    update appointments set dp_status = 'used' where id = v_apt.id;
  end if;

  perform log_activity('CREATE_TRANSACTION', 'Membuat transaksi ' || v_inv || ' senilai ' || v_total ||
      case when v_tip > 0 then ' (tip ' || v_tip || ')' else '' end);

  return jsonb_build_object(
    'transaction', jsonb_build_object(
      'id', v_trx, 'invoice_no', v_inv, 'customer_id', coalesce(payload->>'customer_id', ''),
      'cashier_id', v_uid, 'subtotal', v_sub, 'discount_total', v_order_disc, 'total', v_total,
      'payment_method', v_method, 'cash_received', v_cash, 'change_amount', v_change,
      'status', 'paid', 'created_at', v_now, 'branch_id', v_branch,
      'tip_amount', v_tip, 'tip_barber_id', v_tip_brb, 'tips', v_tips,
      'dp_amount', v_dp, 'dp_appointment_id', case when v_dp > 0 then v_apt.id end,
      'points_earned', v_earned, 'points_redeemed', v_redeemed, 'points_balance', v_balance),
    'items', v_items);
end $function$;
