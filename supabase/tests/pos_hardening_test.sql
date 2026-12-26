-- Tes kasir: harga dari database, kirim ulang tidak dobel, periksa tanpa simpan, poin utuh, batas diskon, void.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
create function pg_temp.tolak(p_no text, p jsonb, p_like text) returns void language plpgsql as $$
begin
  begin perform create_transaction(p); exception when others then
    if sqlerrm not like p_like then raise exception 'TES GAGAL %: pesan %', p_no, sqlerrm; end if; return; end;
  raise exception 'TES GAGAL %: diterima', p_no;
end $$;
do $test$
declare
  u_o uuid := gen_random_uuid(); u_k uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u text;
  s jsonb := '{"item_type":"service","item_id":"PX-S","item_name":"Cukur","barber_id":"PX-B","qty":1,"unit_price":50000}';
  p jsonb := '{"item_type":"product","item_id":"PX-P","item_name":"Pomade","qty":1,"unit_price":60000}';
  q jsonb; r jsonb; r2 jsonb; n int; c customers%rowtype;
begin
  insert into branches(id, name, address, phone, is_active) values ('PX-X', 'X', '', '', true);
  insert into auth.users(id, email) values (u_o, 'pxo@t'), (u_k, 'pxk@t'), (u_b, 'pxb@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'pxo@t', 'owner', 'active'), (u_k, 'Kasir', 'pxk@t', 'admin', 'active'), (u_b, 'Bima', 'pxb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, staff_role, branch_id) values
    ('PX-O', u_o, 'Owner', 'percent', 0, 'manager', 'PX-X'), ('PX-K', u_k, 'Kasir', 'percent', 0, 'cashier', 'PX-X'), ('PX-B', u_b, 'Bima', 'percent', 40, 'barber', 'PX-X');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id)
    select b, d, true, '00:00', '23:59', 'PX-X' from unnest(array['PX-O','PX-K','PX-B']) b, generate_series(0, 6) d;
  insert into services(id, name, price, duration_minutes, is_active) values ('PX-S', 'Cukur', 50000, 30, true), ('PX-N', 'Lama', 50000, 30, false);
  insert into products(id, name, cost_price, sell_price, stock, min_stock, is_active) values ('PX-P', 'Pomade', 1, 60000, 5, 1, true), ('PX-Q', 'Arsip', 1, 60000, 5, 1, false);
  insert into product_stocks(product_id, branch_id, stock) values ('PX-P', 'PX-X', 5), ('PX-Q', 'PX-X', 5);
  insert into customers(id, name, phone, loyalty_points, total_visits) values ('PX-C', 'Cici', '6281299990001', 10, 3);
  insert into shop_settings(key, value) values ('loyalty_points_per_amount', '10000'), ('loyalty_points_earned', '1'), ('loyalty_redemption_rate', '1000')
    on conflict (tenant_id, key) do update set value = excluded.value;
  foreach u in array array[u_o, u_b, u_k]::text[] loop
    perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true); perform shift_open('{"opening_cash":0}');
  end loop;
  q := jsonb_build_object('payment_method', 'QRIS', 'items', jsonb_build_array(s));

  -- 1. isi keranjang diperiksa di database
  perform pg_temp.tolak('1a', jsonb_set(q, '{items,0,unit_price}', '1000'), 'Harga "Cukur" sudah berubah menjadi Rp 50.000%');
  perform pg_temp.tolak('1b', jsonb_set(q, '{items,0,item_id}', '"ZZ"'), '%tidak ditemukan di database%');
  perform pg_temp.tolak('1c', jsonb_set(q, '{items,0,item_id}', '"PX-N"'), '%sudah tidak aktif%');
  perform pg_temp.tolak('1d', jsonb_set(q, '{items,0,barber_id}', '"PX-K"'), '%bukan kasir%');
  perform pg_temp.tolak('1e', jsonb_set(q, '{items,0}', p || '{"qty":0.5}'), '%bilangan bulat%');
  perform pg_temp.tolak('1f', jsonb_set(q, '{items,0}', p || '{"item_id":"PX-Q"}'), '%sudah tidak aktif%');
  perform pg_temp.tolak('1g', q || '{"payment_method":"Kasbon"}', 'Metode pembayaran%');
  perform pg_temp.tolak('1h', q || '{"customer_id":"ZZ"}', 'Data pelanggan tidak ditemukan%');
  perform pg_temp.tolak('1i', q || '{"appointment_id":"ZZ"}', 'Data booking tidak ditemukan%');

  -- 2. periksa tanpa menyimpan
  select count(*) into n from transactions;
  r := check_transaction(jsonb_set(q, '{items,1}', p) || '{"client_ref":"px-1","discount_total":10000,"tips":[{"barber_id":"PX-B","amount":5000}]}');
  if (r->>'due')::numeric <> 105000 or (select count(*) from transactions) <> n or (select stock from products where id = 'PX-P') <> 5
     or exists (select 1 from activity_logs where action = 'CREATE_TRANSACTION' and user_id = u_k::text) then raise exception 'TES GAGAL 2: %', r; end if;
  begin perform check_transaction(jsonb_set(q, '{items,0,unit_price}', '1')); raise exception 'TES GAGAL 2b';
  exception when others then if sqlerrm not like 'Harga%' then raise; end if; end;

  -- 3. kirim ulang tidak dobel
  r := create_transaction(jsonb_set(q, '{items,1}', p) || '{"client_ref":"px-1"}');
  r2 := create_transaction(jsonb_set(q, '{items,1}', p) || '{"client_ref":"px-1"}');
  if r2->'transaction'->>'id' <> r->'transaction'->>'id' or not (r2->>'duplicate')::boolean or jsonb_array_length(r2->'items') <> 2
     or (select stock from products where id = 'PX-P') <> 4 or r ? 'duplicate' then raise exception 'TES GAGAL 3: %', r2; end if;
  if not (check_transaction(q || '{"client_ref":"px-1"}')->>'duplicate')::boolean then raise exception 'TES GAGAL 3b'; end if;
  perform create_transaction(q); perform create_transaction(q); -- aplikasi lama tanpa client_ref tetap jalan

  -- 4. poin
  perform pg_temp.tolak('4a', q || '{"customer_id":"PX-C","discount_total":499,"redeem_points_rp":499}', '%poin utuh%');
  perform pg_temp.tolak('4b', q || '{"customer_id":"PX-C","discount_total":1000,"redeem_points_rp":5000}', '%melebihi potongan%');
  perform pg_temp.tolak('4c', q || '{"discount_total":5000,"redeem_points_rp":5000}', 'Pilih pelanggan%');

  -- 5. batas diskon: poin dan harga booking bukan diskon kasir; Owner tidak dibatasi
  insert into shop_settings(key, value) values ('pos_discount_max_admin', '10') on conflict (tenant_id, key) do update set value = excluded.value;
  perform pg_temp.tolak('5a', q || '{"discount_total":6000}', 'Diskon melebihi batas untuk Kasir (maksimal 10 persen = Rp 5.000)%');
  perform pg_temp.tolak('5b', jsonb_set(q, '{items,0,discount}', '3000') || '{"discount_total":3000}', 'Diskon melebihi batas%');
  perform create_transaction(q || '{"discount_total":5000}');
  if (select details from activity_logs where action = 'CREATE_TRANSACTION' order by created_at desc, id desc limit 1) is null
     or not exists (select 1 from activity_logs where action = 'CREATE_TRANSACTION' and details like '%(diskon Rp 5.000)%') then raise exception 'TES GAGAL 5: log'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform create_transaction(q || '{"branch_id":"PX-X","discount_total":50000}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);

  -- 6. booking ber-DP dengan harga booking 40rb, tukar 10 poin, lalu void setelah shift barber ditutup
  update services set booking_price = 40000 where id = 'PX-S';
  insert into appointments(id, customer_id, barber_id, service_id, appointment_date, appointment_time, status, branch_id, type, price, dp_status, dp_amount)
    values ('PX-A', 'PX-C', 'PX-B', 'PX-S', today_wib()::date, '10:00', 'confirmed', 'PX-X', 'booking', 40000, 'paid', 20000);
  q := jsonb_set(q, '{items,0,discount}', '10000') || '{"payment_method":"Tunai","cash_received":10000,"customer_id":"PX-C","appointment_id":"PX-A","discount_total":10000,"redeem_points_rp":10000}';
  r := create_transaction(q);
  select * into c from customers where id = 'PX-C';
  if c.loyalty_points <> 3 or c.total_visits <> 4 or (r->'transaction'->>'total')::numeric <> 30000 then raise exception 'TES GAGAL 6: % %', c, r; end if;
  perform pg_temp.tolak('6b', q, 'Booking ini sudah selesai%');
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true); perform shift_close('{"closing_cash":0}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  r := void_transaction(r->'transaction'->>'id', 'uji');
  select * into c from customers where id = 'PX-C';
  if c.loyalty_points <> 10 or c.total_visits <> 3 then raise exception 'TES GAGAL 6c: poin % kunjungan %', c.loyalty_points, c.total_visits; end if;
  if (select status || dp_status from appointments where id = 'PX-A') <> 'confirmedpaid' then raise exception 'TES GAGAL 6d'; end if;
  if r->>'message' not like '%dibuka lagi%dikembalikan%Shift Bima sudah ditutup%' then raise exception 'TES GAGAL 6e: %', r; end if;

  -- 7. harga layanan turun setelah booking: harga booking yang lebih tinggi tetap diterima
  update services set price = 35000, is_active = false where id = 'PX-S';
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true); perform shift_open('{"opening_cash":0}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  r := create_transaction(jsonb_build_object('payment_method', 'QRIS', 'appointment_id', 'PX-A', 'customer_id', 'PX-C', 'items', jsonb_build_array(s || '{"unit_price":40000}')));
  if (r->'transaction'->>'dp_amount')::numeric <> 20000 then raise exception 'TES GAGAL 7: %', r; end if;
  raise notice 'Tes kasir: SEMUA LULUS';
end $test$;
