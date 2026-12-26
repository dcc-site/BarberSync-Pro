-- Tes data terbatas saat aplikasi dibuka: data terbaru + riwayat harus sama persis dengan get_all_app_data
-- untuk setiap jabatan, begitu juga ringkasan sepanjang waktu.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid(); u_k uuid := gen_random_uuid();
  u_b uuid := gen_random_uuid(); u_c uuid := gen_random_uuid(); u uuid;
  v_today date := today_wib()::date;
  v_start date := (date_trunc('month', today_wib()::date) - interval '1 month')::date;
  f jsonb; r jsonb; h jsonb; h2 jsonb; k text; i int; d date; br text; brb text; tid text;
begin
  insert into branches(id, name, address, phone, is_active) values ('LD-X', 'X', '', '', true), ('LD-Y', 'Y', '', '', true);
  insert into auth.users(id, email) values (u_o, 'ldo@t'), (u_m, 'ldm@t'), (u_k, 'ldk@t'), (u_b, 'ldb@t'), (u_c, 'ldc@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'O', 'ldo@t', 'owner', 'active'), (u_m, 'M', 'ldm@t', 'manager', 'active'),
    (u_k, 'K', 'ldk@t', 'admin', 'active'), (u_b, 'B', 'ldb@t', 'barber', 'active'), (u_c, 'C', 'ldc@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, staff_role, branch_id) values
    ('LD-M', u_m, 'M', 'percent', 0, 'manager', 'LD-X'), ('LD-K', u_k, 'K', 'percent', 0, 'cashier', 'LD-Y'),
    ('LD-B', u_b, 'B', 'percent', 40, 'barber', 'LD-X'), ('LD-C', u_c, 'C', 'percent', 40, 'barber', 'LD-Y');
  insert into customers(id, name, phone) values ('LD-C0', 'A', '62811111100'), ('LD-C1', 'B', '62811111101'), ('LD-C2', 'C', '62811111102');
  insert into services(id, name, price, duration_minutes) values ('LD-S0', 'Cukur', 50000, 30), ('LD-S1', 'Cuci', 20000, 15);
  insert into products(id, name, cost_price, sell_price, stock, min_stock) values ('LD-P', 'Pomade', 30000, 50000, 5, 1);

  -- 120 transaksi dan booking selama 14 bulan, termasuk tepat di tanggal batas dan satu hari sebelumnya
  for i in 0..119 loop
    d := case i when 0 then v_start when 1 then v_start - 1 when 2 then v_today else v_today - (i * 7 / 2) end;
    br := case when i % 3 = 0 then 'LD-Y' else 'LD-X' end;
    brb := case when i % 2 = 0 then 'LD-B' else 'LD-C' end;
    tid := 'LD-T' || i;
    insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, total, payment_method, status, created_at, branch_id)
    values (tid, 'INV-LD-' || i, case when i % 4 < 3 then 'LD-C' || i % 4 else '' end, case when i % 5 = 0 then u_k when i % 7 = 0 then u_b else u_o end,
      50000 + i, 50000 + i, 'Tunai', case when i % 11 = 0 then 'void' else 'paid' end, d || case when i = 0 then ' 00:00:00' else ' 23:59:59' end, br);
    insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id, qty, unit_price, subtotal, commission_amount) values
      ('LD-I' || i || 'a', tid, 'service', 'LD-S' || i % 2, 'x', brb, 1 + i % 2, 50000, 50000, 20000),
      ('LD-I' || i || 'b', tid, 'product', 'LD-P', 'Pomade', case when i % 6 = 0 then 'LD-B' else '' end, 1, i, i, 0);
    insert into stock_logs(id, product_id, change_type, qty_change, stock_after, created_at) values ('LD-L' || i, 'LD-P', 'sale', -1, 1, d || ' 10:00:00');
    insert into appointments(id, type, customer_id, barber_id, service_id, appointment_date, appointment_time, status, branch_id)
    values ('LD-A' || i, case when i % 9 = 0 then 'walk_in' else 'booking' end, 'LD-C1', brb, 'LD-S0', d, '10:00', 'done', br);
  end loop;
  insert into appointments(id, type, customer_id, barber_id, service_id, appointment_date, appointment_time, status, branch_id)
  values ('LD-AF', 'booking', 'LD-C1', 'LD-B', 'LD-S0', v_today + 90, '10:00', 'pending', 'LD-X');

  foreach u in array array[u_o, u_m, u_k, u_b, u_c] loop
    perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);
    f := get_all_app_data();
    r := get_recent_app_data();
    if jsonb_array_length(f->'transactions') < 10 then raise exception 'TES GAGAL 0: data uji kurang untuk %', u; end if;
    if r->>'historyFrom' <> v_start::text then raise exception 'TES GAGAL 1: batas %', r->>'historyFrom'; end if;
    -- riwayat boleh diambil bertahap: dua potong berurutan
    h := get_app_history(v_start - 100, v_start);
    h2 := get_app_history('0001-01-01', v_start - 100);

    foreach k in array array['transactions', 'transactionItems', 'appointments', 'stockLogs'] loop
      if (select coalesce(jsonb_agg(x order by x->>'id'), '[]') from jsonb_array_elements((h2->k) || (h->k) || (r->k)) x)
         is distinct from (select coalesce(jsonb_agg(x order by x->>'id'), '[]') from jsonb_array_elements(f->k) x)
      then raise exception 'TES GAGAL 2: % berbeda untuk %', k, u; end if;
      if get_recent_app_data('0001-01-01')->k is distinct from f->k then raise exception 'TES GAGAL 3: % dari awal berbeda', k; end if;
      if jsonb_array_length(f->k) > 0 and jsonb_array_length(r->k) >= jsonb_array_length(f->k) then raise exception 'TES GAGAL 4: % tidak dibatasi', k; end if;
    end loop;
    if exists (select 1 from jsonb_array_elements(r->'transactions') x where x->>'created_at' < v_start::text)
       or (u = u_o and not r->'transactions' @> '[{"id":"LD-T0"}]') or r->'transactions' @> '[{"id":"LD-T1"}]'
    then raise exception 'TES GAGAL 5: tanggal batas salah'; end if;
    if not r->'appointments' @> '[{"id":"LD-AF"}]' then raise exception 'TES GAGAL 5: booking mendatang hilang'; end if;
    -- selain itu tidak ada yang berubah
    if (r - array['transactions','transactionItems','appointments','stockLogs','historyFrom','serviceSold','customerLastVisit','bookingsBefore'])
       is distinct from (f - array['transactions','transactionItems','appointments','stockLogs']) then raise exception 'TES GAGAL 6: data lain berubah untuk %', u; end if;

    -- ringkasan = hitungan dari data lengkap
    if r->'serviceSold' is distinct from (select coalesce(jsonb_object_agg(id, n), '{}') from (select x->>'item_id' id, sum((x->>'qty')::numeric) n
         from jsonb_array_elements(f->'transactionItems') x where x->>'item_type' = 'service' group by 1) z) then raise exception 'TES GAGAL 7: layanan terjual %', u; end if;
    if r->'customerLastVisit' is distinct from (select coalesce(jsonb_object_agg(id, m), '{}') from (select x->>'customer_id' id, max(x->>'created_at') m
         from jsonb_array_elements(f->'transactions') x where x->>'status' = 'paid' and x->>'customer_id' <> '' group by 1) z) then raise exception 'TES GAGAL 8: kunjungan terakhir %', u; end if;
    if (select sum((x->>'n')::int) from jsonb_array_elements(r->'bookingsBefore') x)
       is distinct from (select count(*) from jsonb_array_elements(f->'appointments') x where x->>'type' = 'booking' and x->>'appointment_date' < v_start::text)
       or h2->'bookingsBefore' <> '[]' then raise exception 'TES GAGAL 9: jumlah booking lama'; end if;
    -- pembatasan tidak tertinggal untuk panggilan berikutnya
    if get_all_app_data()->'transactions' is distinct from f->'transactions' then raise exception 'TES GAGAL 10'; end if;
  end loop;

  -- p_from yang lebih baru tidak memperpendek data; rentang terbalik ditolak
  if get_recent_app_data(v_today)->>'historyFrom' <> v_start::text then raise exception 'TES GAGAL 11'; end if;
  begin perform get_app_history(v_start, v_start); raise exception 'TES GAGAL 12';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  perform set_config('request.jwt.claims', '', true);
  begin perform get_recent_app_data(); raise exception 'TES GAGAL 13: tanpa login';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  if has_function_privilege('anon', 'get_recent_app_data(date)', 'execute') or has_function_privilege('anon', 'get_app_history(date,date)', 'execute')
     or has_function_privilege('authenticated', 'app_history_summary(date)', 'execute') then raise exception 'TES GAGAL 14'; end if;
  raise notice 'Tes data terbatas saat dibuka: SEMUA LULUS';
end $test$;
