create or replace function save_product(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_cost numeric := coalesce(nullif(payload->>'cost_price', '')::numeric, 0);
  v_sell numeric := coalesce(nullif(payload->>'sell_price', '')::numeric, 0);
  v_unl boolean := coalesce(payload->>'is_unlimited', 'false') = 'true';
  v_stock int; v_min int := coalesce(nullif(payload->>'min_stock', '')::numeric, 0);
  v_active boolean := coalesce(payload->>'is_active', 'true') <> 'false';
  v_prev int; v_new text; v_name text; v_sku text;
begin
  v_name := app_assert(array['owner','manager']);
  select name into v_name from profiles where id = auth.uid();
  if trim(coalesce(payload->>'name', '')) = '' then raise exception 'Nama produk wajib diisi.'; end if;
  v_stock := case when v_unl then 999999 else coalesce(nullif(payload->>'stock', '')::numeric, 0) end;
  if v_cost < 0 or v_sell < 0 or (not v_unl and v_stock < 0) or v_min < 0 then
    raise exception 'Harga dan stok produk tidak boleh negatif.';
  end if;

  if v_id is not null then
    select stock into v_prev from products where id = v_id for update;
    if not found then raise exception 'Produk tidak ditemukan.'; end if;
    update products
       set name = trim(payload->>'name'), sku = coalesce(payload->>'sku', ''),
           category = coalesce(nullif(payload->>'category', ''), 'Styling'),
           cost_price = v_cost, sell_price = v_sell, stock = v_stock, min_stock = v_min, is_active = v_active
     where id = v_id;
    if not v_unl and v_stock <> v_prev then
      insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes)
      values (gen_id('STK'), v_id, 'adjustment', v_stock - v_prev, v_stock, 'MANUAL',
              'Penyesuaian stok produk oleh ' || v_name);
    end if;
    return jsonb_build_object('success', true, 'message', 'Data produk berhasil diperbarui.');
  end if;

  v_new := gen_id('PRD');
  v_sku := coalesce(nullif(payload->>'sku', ''), 'SKU-' || floor(100 + random() * 900)::int);
  insert into products(id, name, sku, category, cost_price, sell_price, stock, min_stock, is_active)
  values (v_new, trim(payload->>'name'), v_sku, coalesce(nullif(payload->>'category', ''), 'Styling'),
          v_cost, v_sell, v_stock, v_min, v_active);
  if not v_unl and v_stock > 0 then
    insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes)
    values (gen_id('STK'), v_new, 'restock', v_stock, v_stock, 'INIT', 'Stok awal produk baru');
  end if;
  return jsonb_build_object('success', true, 'message', 'Produk baru berhasil ditambahkan.');
end $$;

create or replace function adjust_product_stock(p_id text, p_qty numeric, p_notes text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_cur int; v_next int;
begin
  perform app_assert(array['owner','manager','admin']);
  if p_qty is null or p_qty = 0 then raise exception 'Jumlah perubahan stok tidak valid.'; end if;
  select stock into v_cur from products where id = p_id for update;
  if not found then raise exception 'Produk tidak ditemukan.'; end if;
  v_next := v_cur + p_qty;
  if v_next < 0 then raise exception 'Stok tidak boleh kurang dari 0.'; end if;
  update products set stock = v_next where id = p_id;
  insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes)
  values (gen_id('STK'), p_id, case when p_qty > 0 then 'restock' else 'adjustment' end, p_qty, v_next, 'ADJ',
          coalesce(nullif(p_notes, ''), case when p_qty > 0 then 'Restock barang masuk' else 'Penyesuaian stok' end));
  return jsonb_build_object('success', true, 'message', 'Stok berhasil diperbarui menjadi ' || v_next);
end $$;

create or replace function delete_product(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from products where id = p_id;
  if not found then raise exception 'Produk tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Produk berhasil dihapus.');
end $$;

create or replace function create_commission_payout(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_comm numeric := coalesce(nullif(payload->>'total_commission', '')::numeric, 0);
  v_bonus numeric := coalesce(nullif(payload->>'bonus_amount', '')::numeric, 0);
  v_status text := coalesce(nullif(payload->>'status', ''), 'paid');
begin
  perform app_assert(array['owner','manager']);
  if coalesce(payload->>'barber_id', '') = '' or trim(coalesce(payload->>'period_label', '')) = '' then
    raise exception 'Barber dan periode pencairan wajib diisi.';
  end if;
  if v_comm < 0 or v_bonus < 0 then raise exception 'Nominal komisi dan bonus tidak boleh negatif.'; end if;
  insert into commission_payouts(id, barber_id, period_label, total_commission, bonus_amount, total_paid, status, paid_at, recorded_by)
  values (gen_id('PAY'), payload->>'barber_id', trim(payload->>'period_label'), v_comm, v_bonus, v_comm + v_bonus,
          v_status, case when v_status = 'paid' then now_wib() else '' end, auth.uid());
  return jsonb_build_object('success', true, 'message', 'Catatan pencairan komisi & bonus berhasil disimpan.');
end $$;

create or replace function mark_payout_paid(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner','manager']);
  update commission_payouts set status = 'paid', paid_at = now_wib() where id = p_id;
  if not found then raise exception 'Data pencairan komisi tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Status pencairan ditandai sudah dibayar.');
end $$;

create or replace function save_expense(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_amount numeric := coalesce(nullif(payload->>'amount', '')::numeric, 0);
  v_date date := coalesce(nullif(payload->>'expense_date', '')::date, (now() at time zone 'Asia/Jakarta')::date);
begin
  perform app_assert(array['owner','manager']);
  if trim(coalesce(payload->>'category', '')) = '' or trim(coalesce(payload->>'description', '')) = '' then
    raise exception 'Kategori dan keterangan pengeluaran wajib diisi.';
  end if;
  if v_amount <= 0 then raise exception 'Nominal pengeluaran harus lebih dari 0.'; end if;

  if v_id is not null then
    update expenses set category = trim(payload->>'category'), description = trim(payload->>'description'),
           amount = v_amount, expense_date = v_date
     where id = v_id;
    if not found then raise exception 'Data pengeluaran tidak ditemukan.'; end if;
    return jsonb_build_object('success', true, 'message', 'Pengeluaran berhasil diperbarui.');
  end if;

  insert into expenses(id, category, description, amount, expense_date, recorded_by)
  values (gen_id('EXP'), trim(payload->>'category'), trim(payload->>'description'), v_amount, v_date, auth.uid());
  return jsonb_build_object('success', true, 'message', 'Pengeluaran berhasil dicatat.');
end $$;

create or replace function delete_expense(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from expenses where id = p_id;
  if not found then raise exception 'Data pengeluaran tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Pengeluaran berhasil dihapus.');
end $$;

create or replace function save_shop_settings(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  insert into shop_settings(key, value)
  select k, coalesce(v, '') from jsonb_each_text(coalesce(payload, '{}'::jsonb)) as t(k, v)
  on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('success', true, 'message', 'Pengaturan toko berhasil disimpan.');
end $$;

create or replace function save_permissions(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from permissions where true;
  insert into permissions(role, allowed_modules)
  select k, coalesce(v, '') from jsonb_each_text(coalesce(payload, '{}'::jsonb)) as t(k, v);
  perform log_activity('UPDATE_PERMISSIONS', 'Memperbarui hak akses modul peran');
  return jsonb_build_object('success', true, 'message', 'Hak akses modul berhasil disimpan.');
end $$;

create or replace function save_branch(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id text := nullif(payload->>'id', '');
begin
  perform app_assert(array['owner']);
  if trim(coalesce(payload->>'name', '')) = '' then raise exception 'Nama cabang wajib diisi.'; end if;
  if v_id is not null and exists (select 1 from branches where id = v_id) then
    update branches set name = trim(payload->>'name'), address = coalesce(payload->>'address', ''),
           phone = coalesce(payload->>'phone', ''), is_active = coalesce(payload->>'is_active', 'true') <> 'false'
     where id = v_id;
  else
    insert into branches(id, name, address, phone, is_active)
    values (gen_id('BRC'), trim(payload->>'name'), coalesce(payload->>'address', ''), coalesce(payload->>'phone', ''), true);
  end if;
  return jsonb_build_object('success', true, 'message', 'Cabang berhasil disimpan.');
end $$;

create or replace function delete_branch(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from branches where id = p_id;
  if not found then raise exception 'Cabang tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Cabang berhasil dihapus.');
end $$;

create or replace function clear_sample_data() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from transaction_items where true;
  delete from transactions where true;
  delete from stock_logs where true;
  delete from commission_payouts where true;
  delete from expenses where true;
  delete from appointments where true;
  delete from customers where true;
  delete from barbers where true;
  delete from services where true;
  delete from products where true;
  delete from branches where true;
  delete from activity_logs where true;
  perform log_activity('CLEAR_DATA', 'Menghapus seluruh data contoh');
  return jsonb_build_object('success', true, 'message', 'Seluruh data contoh berhasil dihapus dari sistem.');
end $$;

revoke all on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke all on functions from public, anon, authenticated;

grant execute on function
  get_my_profile(), get_all_app_data(),
  create_transaction(jsonb), void_transaction(text, text),
  save_appointment(jsonb), update_appointment_status(text, text), delete_appointment(text),
  save_customer(jsonb), delete_customer(text),
  save_barber(jsonb), update_barber_status(text, text), delete_barber(text),
  save_service(jsonb), delete_service(text),
  save_product(jsonb), adjust_product_stock(text, numeric, text), delete_product(text),
  create_commission_payout(jsonb), mark_payout_paid(text),
  save_expense(jsonb), delete_expense(text),
  save_shop_settings(jsonb), save_permissions(jsonb),
  save_branch(jsonb), delete_branch(text), clear_sample_data()
to authenticated;

grant execute on function now_wib(), today_wib() to service_role;
