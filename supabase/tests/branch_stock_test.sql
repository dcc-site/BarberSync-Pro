-- Tes stok per cabang: penjualan, void, restock, pindah stok, log bercabang, hak staf, dan isolasi antar tenant.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
create function pg_temp.masuk(p uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p)::text, true) $$;
create function pg_temp.tolak(p_no text, p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    if sqlerrm not like p_like then raise exception 'TES GAGAL %: pesan %', p_no, sqlerrm; end if; return; end;
  raise exception 'TES GAGAL %: diterima', p_no;
end $$;
-- "stok A/stok B/jumlah toko"
create function pg_temp.stok(p text) returns text language sql as $$
  select coalesce((select stock from product_stocks where product_id = p and branch_id = 'ST-A'), 0) || '/' ||
         coalesce((select stock from product_stocks where product_id = p and branch_id = 'ST-B'), 0) || '/' ||
         (select stock from products where id = p) $$;
create function pg_temp.sama(p_no text, p_got text, p_want text) returns void language plpgsql as $$
begin if p_got is distinct from p_want then raise exception 'TES GAGAL %: % (seharusnya %)', p_no, p_got, p_want; end if; end $$;

do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  u_t uuid := gen_random_uuid(); u uuid; r jsonb; q jsonb; v_old text; v_id text; n int; l stock_logs%rowtype;
begin
  -- Toko dengan 2 cabang (tenant sendiri), dan tenant lain T
  insert into tenants(id, slug, name, plan) values ('TNT-ST', 'stok-st', 'Stok ST', 'bisnis'), ('TNT-SL', 'stok-sl', 'Stok SL', 'bisnis');
  insert into auth.users(id, email) values (u_o, 'sto@t'), (u_m, 'stm@t'), (u_a, 'sta@t'), (u_b, 'stb@t'), (u_t, 'stt@t');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_o, 'Owner', 'sto@t', 'owner', 'active', 'TNT-ST'),
    (u_m, 'Manajer', 'stm@t', 'manager', 'active', 'TNT-ST'), (u_a, 'Kasir A', 'sta@t', 'admin', 'active', 'TNT-ST'),
    (u_b, 'Kasir B', 'stb@t', 'admin', 'active', 'TNT-ST'), (u_t, 'Owner T', 'stt@t', 'owner', 'active', 'TNT-SL');
  insert into user_permissions(user_id, allowed_modules, tenant_id) values (u_a, 'pos,products', 'TNT-ST');

  -- 1. produk dibuat sebelum ada cabang: stoknya diterima cabang pertama; toko satu cabang tetap bisa memakai satu angka
  perform pg_temp.masuk(u_o);
  perform save_product('{"name":"Pomade","sell_price":60000,"stock":7}');
  select id into v_id from products where name = 'Pomade' and tenant_id = 'TNT-ST';
  insert into branches(id, name, is_active, created_at, tenant_id) values ('ST-A', 'Cabang A', true, '2026-01-01 00:00:00', 'TNT-ST');
  perform pg_temp.sama('1a', pg_temp.stok(v_id), '7/0/7');
  perform save_product(jsonb_build_object('id', v_id, 'name', 'Pomade', 'sell_price', 60000, 'stock', 10));
  perform pg_temp.sama('1b', pg_temp.stok(v_id), '10/0/10');
  perform adjust_product_stock(v_id, -1);
  perform adjust_product_stock(v_id, 1);
  select * into l from stock_logs where product_id = v_id order by created_at desc, id desc limit 1;
  perform pg_temp.sama('1c', l.branch_id, 'ST-A');

  -- 2. cabang kedua mulai dari 0; tanpa pilihan cabang ditolak; pindah stok
  insert into branches(id, name, is_active, created_at, tenant_id) values ('ST-B', 'Cabang B', true, '2026-02-01 00:00:00', 'TNT-ST'),
    ('ST-C', 'Cabang C', false, '2025-01-01 00:00:00', 'TNT-ST');
  insert into branches(id, name, is_active, tenant_id) values ('SL-X', 'Cabang T', true, 'TNT-SL');
  perform pg_temp.tolak('2a', format('select adjust_product_stock(%L, 5)', v_id), '%Pilih cabangnya dulu%');
  perform pg_temp.tolak('2b', format('select save_product(%L)', jsonb_build_object('id', v_id, 'name', 'Pomade', 'sell_price', 60000, 'stock', 12)), '%Pilih cabangnya dulu%');
  perform save_product(jsonb_build_object('id', v_id, 'name', 'Pomade 100g', 'sell_price', 60000, 'stock', 10)); -- angka sama: hanya nama yang berubah
  r := transfer_product_stock(v_id, 'ST-A', 'ST-B', 4);
  perform pg_temp.sama('2c', pg_temp.stok(v_id), '6/4/10');
  select count(*) into n from stock_logs where product_id = v_id and
    ((change_type = 'transfer_out' and branch_id = 'ST-A' and qty_change = -4 and stock_after = 6)
     or (change_type = 'transfer_in' and branch_id = 'ST-B' and qty_change = 4 and stock_after = 4));
  perform pg_temp.sama('2d', n::text, '2');
  perform pg_temp.tolak('2e', format('select transfer_product_stock(%L, ''ST-A'', ''ST-B'', 7)', v_id), 'Stok "Pomade 100g" di Cabang A hanya 6.');
  perform pg_temp.tolak('2f', format('select transfer_product_stock(%L, ''ST-A'', ''ST-A'', 1)', v_id), '%tidak boleh sama%');
  perform pg_temp.tolak('2g', format('select transfer_product_stock(%L, ''ST-A'', ''ST-C'', 1)', v_id), '%tidak aktif%');
  perform pg_temp.tolak('2h', format('select transfer_product_stock(%L, ''ST-A'', ''ST-B'', 0.5)', v_id), '%bilangan bulat%');
  perform pg_temp.tolak('2i', format('select transfer_product_stock(%L, ''ST-A'', ''ST-B'', -1)', v_id), '%lebih dari 0%');
  perform pg_temp.sama('2j', pg_temp.stok(v_id), '6/4/10');

  -- 3. penjualan hanya mengurangi cabang kasirnya
  insert into barbers(id, user_id, name, commission_type, commission_value, staff_role, branch_id, tenant_id) values
    ('ST-KO', u_o, 'Owner', 'percent', 0, 'manager', null, 'TNT-ST'), ('ST-KM', u_m, 'Manajer', 'percent', 0, 'manager', 'ST-A', 'TNT-ST'),
    ('ST-KA', u_a, 'Kasir A', 'percent', 0, 'cashier', 'ST-A', 'TNT-ST'), ('ST-KB', u_b, 'Kasir B', 'percent', 0, 'cashier', 'ST-B', 'TNT-ST');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id, tenant_id)
    select 'ST-K' || x, d, true, '00:00', '23:59', case x when 'B' then 'ST-B' else 'ST-A' end, 'TNT-ST'
      from unnest(array['O', 'M', 'A', 'B']) x, generate_series(0, 6) d;
  foreach u in array array[u_o, u_a, u_b] loop perform pg_temp.masuk(u); perform shift_open('{"opening_cash":0}'); end loop;
  q := jsonb_build_object('payment_method', 'QRIS', 'items', jsonb_build_array(jsonb_build_object(
    'item_type', 'product', 'item_id', v_id, 'item_name', 'Pomade', 'qty', 3, 'unit_price', 60000)));
  perform pg_temp.masuk(u_b);
  r := create_transaction(q || '{"branch_id":"ST-A"}');   -- pilihan cabang dari kasir diabaikan
  perform pg_temp.sama('3a', pg_temp.stok(v_id), '6/1/7');
  select * into l from stock_logs where reference_id = r->'transaction'->>'invoice_no' and tenant_id = 'TNT-ST';
  perform pg_temp.sama('3b', l.branch_id || l.change_type || l.qty_change || '>' || l.stock_after, 'ST-Bsale-3>1');
  perform pg_temp.tolak('3c', format('select create_transaction(%L)', q), 'Stok produk "Pomade 100g" di Cabang B tidak mencukupi (tersisa 1).');
  -- dua baris produk yang sama dijumlahkan
  perform pg_temp.tolak('3d', format('select create_transaction(%L)', jsonb_set(jsonb_set(q, '{items,0,qty}', '1'), '{items,1}', q->'items'->0 || '{"qty":1}')), '%tidak mencukupi%');
  perform pg_temp.masuk(u_o);
  perform pg_temp.tolak('3e', format('select create_transaction(%L)', q), '%Pilih cabangnya dulu%');
  perform create_transaction(jsonb_set(q, '{items,0,qty}', '2') || '{"branch_id":"ST-A"}');
  perform pg_temp.sama('3f', pg_temp.stok(v_id), '4/1/5');

  -- 4. void kembali ke cabang asal, siapa pun yang membatalkan; walau cabangnya sudah nonaktif
  perform pg_temp.masuk(u_m);
  perform void_transaction(r->'transaction'->>'id', 'uji');
  perform pg_temp.sama('4a', pg_temp.stok(v_id), '4/4/8');
  select * into l from stock_logs where change_type = 'void_return' and product_id = v_id;
  perform pg_temp.sama('4b', l.branch_id || l.stock_after, 'ST-B4');
  perform pg_temp.tolak('4c', format('select void_transaction(%L)', r->'transaction'->>'id'), '%sudah dibatalkan%');
  perform pg_temp.sama('4d', pg_temp.stok(v_id), '4/4/8');
  -- transaksi dari sebelum migrasi: log-nya tanpa cabang, cabang diambil dari transaksinya
  perform pg_temp.masuk(u_b);
  r := create_transaction(jsonb_set(q, '{items,0,qty}', '1'));
  update stock_logs set branch_id = null where reference_id = r->'transaction'->>'invoice_no' and tenant_id = 'TNT-ST';
  update branches set is_active = false where id = 'ST-B';
  perform pg_temp.masuk(u_o);
  perform void_transaction(r->'transaction'->>'id');
  update branches set is_active = true where id = 'ST-B';
  perform pg_temp.sama('4e', pg_temp.stok(v_id), '4/4/8');

  -- 5. staf hanya mengubah stok cabangnya; Owner semua cabang
  perform pg_temp.masuk(u_a);
  perform adjust_product_stock(v_id, 2);
  perform adjust_product_stock(v_id, 1, null, 'ST-A');
  perform pg_temp.sama('5a', pg_temp.stok(v_id), '7/4/11');
  perform pg_temp.tolak('5b', format('select adjust_product_stock(%L, 5, null, ''ST-B'')', v_id), '%hanya bisa mengubah stok cabang tempat Anda bertugas%');
  perform pg_temp.tolak('5c', format('select adjust_product_stock(%L, -8)', v_id), '%tidak boleh kurang dari 0%');
  perform pg_temp.tolak('5d', format('select transfer_product_stock(%L, ''ST-A'', ''ST-B'', 1)', v_id), 'Akses ditolak%');
  perform pg_temp.masuk(u_m);
  perform pg_temp.tolak('5e', format('select transfer_product_stock(%L, ''ST-A'', ''ST-B'', 1)', v_id), 'Akses ditolak%');
  perform pg_temp.tolak('5f', format('select save_product(%L)', jsonb_build_object('id', v_id, 'name', 'X', 'sell_price', 1, 'stocks', '[{"branch_id":"ST-B","stock":99}]'::jsonb)), '%hanya bisa mengubah stok cabang%');
  perform pg_temp.tolak('5g', format('select save_product(%L)', jsonb_build_object('id', v_id, 'name', 'X', 'sell_price', 1, 'is_unlimited', true)), 'Hanya Owner%');
  perform save_product(jsonb_build_object('id', v_id, 'name', 'Pomade', 'sell_price', 60000, 'stocks', '[{"branch_id":"ST-A","stock":5}]'::jsonb));
  perform pg_temp.sama('5h', pg_temp.stok(v_id), '5/4/9');
  perform pg_temp.masuk(u_o);
  perform adjust_product_stock(v_id, 1, null, 'ST-B');
  perform pg_temp.sama('5i', pg_temp.stok(v_id), '5/5/10');
  perform pg_temp.tolak('5j', format('select save_product(%L)', jsonb_build_object('id', v_id, 'name', 'X', 'sell_price', 1, 'stocks', '[{"branch_id":"ST-B","stock":1.5}]'::jsonb)), '%bilangan bulat%');

  -- 6. antar tenant: T tidak melihat, tidak mengubah, dan tidak bisa menitipkan stok ke cabang toko lain
  perform pg_temp.masuk(u_t);
  if get_all_app_data()::text like '%ST-A%' or get_all_app_data()::text like '%' || v_id || '%' then raise exception 'TES GAGAL 6a: data toko lain terlihat'; end if;
  perform pg_temp.tolak('6b', format('select adjust_product_stock(%L, 5, null, ''ST-A'')', v_id), 'Produk tidak ditemukan.');
  perform pg_temp.tolak('6c', format('select transfer_product_stock(%L, ''ST-A'', ''ST-B'', 1)', v_id), 'Cabang asal tidak ditemukan.');
  perform pg_temp.tolak('6d', format('select save_product(%L)', jsonb_build_object('id', v_id, 'name', 'Dibajak', 'sell_price', 1)), 'Produk tidak ditemukan.');
  perform save_product('{"name":"Clay T","sell_price":1000,"stocks":[{"branch_id":"SL-X","stock":9}]}');
  select id into v_old from products where name = 'Clay T';
  perform pg_temp.tolak('6e', format('select adjust_product_stock(%L, 5, null, ''ST-A'')', v_old), 'Cabang tidak ditemukan.');
  perform pg_temp.tolak('6f', format('select transfer_product_stock(%L, ''SL-X'', ''ST-A'', 1)', v_old), 'Cabang tujuan tidak ditemukan%');
  perform pg_temp.tolak('6g', 'select save_product(''{"name":"Titip","sell_price":1,"stocks":[{"branch_id":"ST-A","stock":1}]}'')', 'Cabang tidak ditemukan.');
  perform pg_temp.tolak('6h', format('insert into product_stocks(tenant_id, product_id, branch_id, stock) values (''TNT-SL'', %L, ''ST-A'', 1)', v_old), '%foreign key%');
  perform pg_temp.tolak('6i', format('insert into stock_logs(id, tenant_id, product_id, branch_id, change_type) values (''X'', ''TNT-SL'', %L, ''ST-A'', ''sale'')', v_old), '%foreign key%');
  perform pg_temp.masuk(u_o);
  perform pg_temp.tolak('6j', format('select adjust_product_stock(%L, 5, null, ''ST-A'')', v_old), 'Produk tidak ditemukan.');
  perform pg_temp.tolak('6k', format('select transfer_product_stock(%L, ''ST-A'', ''SL-X'', 1)', v_id), 'Cabang tujuan tidak ditemukan%');
  if get_all_app_data()::text like '%SL-X%' then raise exception 'TES GAGAL 6l'; end if;
  perform pg_temp.sama('6m', pg_temp.stok(v_id), '5/5/10');
  if (select stock from product_stocks where product_id = v_old) <> 9 then raise exception 'TES GAGAL 6n'; end if;
  -- tabel dan fungsi bantu tidak bisa disentuh langsung dari aplikasi
  if has_table_privilege('authenticated', 'product_stocks', 'select') or has_table_privilege('anon', 'product_stocks', 'select')
     or has_function_privilege('authenticated', 'stock_move(text,text,int,text,text,text,text)', 'execute')
     or has_function_privilege('anon', 'transfer_product_stock(text,text,text,numeric,text)', 'execute')
     or has_function_privilege('anon', 'adjust_product_stock(text,numeric,text,text)', 'execute') then raise exception 'TES GAGAL 6o: hak akses'; end if;

  -- 7. hapus cabang: tidak boleh selama ada stok atau riwayat stok
  insert into branches(id, name, is_active, tenant_id) values ('ST-D', 'Cabang D', true, 'TNT-ST'), ('ST-E', 'Cabang E', true, 'TNT-ST');
  perform transfer_product_stock(v_id, 'ST-A', 'ST-D', 1);
  perform pg_temp.tolak('7a', 'select delete_branch(''ST-D'')', '%masih menyimpan stok%');
  perform transfer_product_stock(v_id, 'ST-D', 'ST-A', 1);
  perform pg_temp.tolak('7b', 'select delete_branch(''ST-D'')', '%riwayat stok%');
  perform delete_branch('ST-E');

  -- 8. stok tak terbatas: tidak pernah berkurang; kembali terbatas mulai dari angka yang diisi
  perform save_product(jsonb_build_object('id', v_id, 'name', 'Pomade', 'sell_price', 60000, 'is_unlimited', true, 'stock', 999999));
  perform create_transaction(q || '{"branch_id":"ST-B"}');
  perform pg_temp.sama('8a', pg_temp.stok(v_id), '0/0/999999');
  perform pg_temp.tolak('8b', format('select adjust_product_stock(%L, 5, null, ''ST-A'')', v_id), '%tak terbatas%');
  perform save_product(jsonb_build_object('id', v_id, 'name', 'Pomade', 'sell_price', 60000, 'stocks', '[{"branch_id":"ST-A","stock":3},{"branch_id":"ST-B","stock":2}]'::jsonb));
  perform pg_temp.sama('8c', pg_temp.stok(v_id), '3/2/5');

  -- 9. jumlah toko selalu sama dengan jumlah semua cabang
  if exists (select 1 from products p where not p.is_unlimited and p.tenant_id in ('TNT-ST', 'TNT-SL')
              and p.stock <> (select coalesce(sum(s.stock), 0) from product_stocks s where s.product_id = p.id)) then raise exception 'TES GAGAL 9'; end if;
  raise notice 'Tes stok per cabang: SEMUA LULUS';
end $test$;
