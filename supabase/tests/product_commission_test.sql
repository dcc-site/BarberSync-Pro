-- Tes komisi produk: hitungan, penjual, gaji per cabang, dan proteksi.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_k uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_c uuid := gen_random_uuid();
  m text := left(today_wib(), 7); r jsonb; g jsonb; g0 jsonb; x jsonb; v numeric; t1 text;
begin
  insert into branches(id, name, address, phone, is_active) values ('KP-X', 'X', '', '', true), ('KP-Y', 'Y', '', '', true);
  insert into auth.users(id, email) values (u_o, 'kpo@t'), (u_k, 'kpk@t'), (u_b, 'kpb@t'), (u_c, 'kpc@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'kpo@t', 'owner', 'active'),
    (u_k, 'Kasir', 'kpk@t', 'admin', 'active'), (u_b, 'Bima', 'kpb@t', 'barber', 'active'), (u_c, 'Cici', 'kpc@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id, salary_protection, bonus_amount, bonus_type, bonus_target) values
    ('KP-K', u_k, 'Kasir', 'percent', 0, 'available', 'cashier', 'KP-X', 0, 0, 'fixed', 0),
    ('KP-B', u_b, 'Bima', 'percent', 40, 'available', 'barber', 'KP-X', 100000, 30000, 'fixed', 90000),
    ('KP-C', u_c, 'Cici', 'percent', 40, 'available', 'barber', 'KP-Y', 0, 0, 'fixed', 0);
  insert into payroll_protection(barber_id, period_month, eligible) values ('KP-B', m, true);
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id)
    select b, extract(dow from today_wib()::date)::int, true, '00:00', '23:59', 'KP-X' from unnest(array['KP-K','KP-B']) b;

  -- 1. simpan produk dan validasi
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  foreach x in array array['{"commission_type":"percent","commission_value":101}','{"commission_type":"fixed","commission_value":-1}',
      '{"commission_type":"fixed","commission_value":100001}','{"commission_type":"lain","commission_value":1}']::jsonb[] loop
    begin perform save_product('{"name":"KP Salah","sell_price":100000,"stock":5}'::jsonb || x); raise exception 'TES GAGAL 1: % diterima', x;
    exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  end loop;
  perform save_product('{"name":"KP Persen","sell_price":100000,"stocks":[{"branch_id":"KP-X","stock":50}],"commission_type":"percent","commission_value":10}');
  perform save_product('{"name":"KP Tetap","sell_price":50000,"stocks":[{"branch_id":"KP-X","stock":50}],"commission_type":"fixed","commission_value":5000}');
  perform save_product('{"name":"KP Nol","sell_price":20000,"stocks":[{"branch_id":"KP-X","stock":50}]}');
  delete from stock_logs where product_id in (select id from products where name like 'KP %');
  delete from product_stocks where product_id in (select id from products where name like 'KP %');
  update products set id = 'KP-P' where name = 'KP Persen'; update products set id = 'KP-T' where name = 'KP Tetap'; update products set id = 'KP-N' where name = 'KP Nol';
  insert into product_stocks(product_id, branch_id, stock) values ('KP-P', 'KP-X', 50), ('KP-T', 'KP-X', 50), ('KP-N', 'KP-X', 50);
  -- aplikasi lama tidak mengirim komisi: nilainya tetap
  perform save_product('{"id":"KP-T","name":"KP Tetap","sell_price":50000,"stock":50}');
  if (select commission_value from products where id = 'KP-T') <> 5000 or (select commission_value from products where id = 'KP-N') <> 0 then raise exception 'TES GAGAL 1: nilai komisi'; end if;

  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true); perform shift_open('{"opening_cash":0}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true); perform shift_open('{"opening_cash":0}');

  -- 2. kasir tidak boleh jadi penjual produk berkomisi
  begin
    perform create_transaction('{"payment_method":"QRIS","items":[{"item_type":"product","item_id":"KP-P","item_name":"P","barber_id":"KP-K","qty":1,"unit_price":100000}]}');
    raise exception 'TES GAGAL 2: kasir diterima';
  exception when others then if sqlerrm not like '%Kasir tidak menerima%' then raise; end if; end;

  -- 3. persen setelah diskon item & diskon total (200rb - 20rb; diskon total 10% -> 162rb x 10%); nominal 2 pcs; tanpa komisi & tanpa penjual = 0
  r := create_transaction('{"payment_method":"QRIS","discount_total":30000,"items":[
    {"item_type":"product","item_id":"KP-P","item_name":"P","barber_id":"KP-B","qty":2,"unit_price":100000,"discount":20000},
    {"item_type":"product","item_id":"KP-T","item_name":"T","barber_id":"KP-B","qty":2,"unit_price":50000},
    {"item_type":"product","item_id":"KP-N","item_name":"N","barber_id":"KP-B","qty":1,"unit_price":20000}]}');
  t1 := r->'transaction'->>'id';
  if (select string_agg(commission_amount::text || ':' || barber_id, ',' order by item_id) from transaction_items where transaction_id = t1) <> '0:,16200:KP-B,10000:KP-B' then
    raise exception 'TES GAGAL 3: %', (select jsonb_agg(to_jsonb(i)) from transaction_items i where transaction_id = t1);
  end if;
  r := create_transaction('{"payment_method":"QRIS","items":[{"item_type":"product","item_id":"KP-P","item_name":"P","barber_id":"","qty":1,"unit_price":100000}]}');
  if (r->'items'->0->>'commission_amount')::numeric <> 0 then raise exception 'TES GAGAL 3: tanpa penjual'; end if;
  -- nominal tidak melebihi harga bersih
  r := create_transaction('{"payment_method":"QRIS","items":[{"item_type":"product","item_id":"KP-T","item_name":"T","barber_id":"KP-B","qty":1,"unit_price":50000,"discount":48000}]}');
  if (r->'items'->0->>'commission_amount')::numeric <> 2000 then raise exception 'TES GAGAL 3: batas nominal %', r; end if;

  -- 4. gaji: komisi produk 28.200 di luar proteksi (tetap 100rb) dan tidak memenuhi target bonus
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  g := payroll_calc('KP-B', m);
  if (g->>'product_commission')::numeric <> 28200 or (g->>'commission')::numeric <> 0 or (g->>'protection')::numeric <> 100000 or (g->>'bonus')::numeric <> 0
     or (g->>'total')::numeric <> 128200 or (g->>'remaining_commission')::numeric <> 128200 or (g->>'service_count')::int <> 0 then raise exception 'TES GAGAL 4: %', g; end if;
  -- laporan shift kasir tidak memuat komisi milik barber
  if (shift_cash_summary((select id from barber_shifts where barber_id = 'KP-K' limit 1))->>'commission')::numeric <> 0 then raise exception 'TES GAGAL 4: komisi shift kasir'; end if;

  -- 5. pembayaran penuh bisa dicatat, sisa nol
  perform create_commission_payout(jsonb_build_object('barber_id','KP-B','period_month',m,'branch_id','KP-X','total_commission',128200,'status','paid'));
  g := payroll_split('KP-B', m)->0;
  if (g->>'remaining')::numeric <> 0 or (g->>'remaining_commission')::numeric <> 0 then raise exception 'TES GAGAL 5: %', g; end if;

  -- 6. barber cabang Y menjual di cabang X: gajinya muncul di cabang X, jumlah semua cabang = gaji penuh
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform create_transaction('{"payment_method":"QRIS","items":[{"item_type":"product","item_id":"KP-P","item_name":"P","barber_id":"KP-C","qty":1,"unit_price":100000}]}');
  g0 := payroll_calc('KP-C', m); r := payroll_split('KP-C', m);
  select sum((value->>'total')::numeric) into v from jsonb_array_elements(r);
  if jsonb_array_length(r) <> 2 or v <> 10000 or (g0->>'total')::numeric <> 10000
     or (select (value->>'product_commission')::numeric from jsonb_array_elements(r) where value->>'branch_id' = 'KP-X') <> 10000 then raise exception 'TES GAGAL 6: %', r; end if;

  -- 7. void: komisi hilang dari gaji dan stok kembali
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform void_transaction(t1, 'uji');
  if (payroll_calc('KP-B', m)->>'product_commission')::numeric <> 2000 then raise exception 'TES GAGAL 7'; end if;
  raise notice 'Tes komisi produk: SEMUA LULUS';
end $test$;
