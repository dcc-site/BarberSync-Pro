-- Tes skenario tip barber (QRIS & tunai) dan pengaruhnya ke laci kas.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_k uuid := gen_random_uuid(); u_o uuid := gen_random_uuid();
  r jsonb; rep jsonb; sh_a text; sh_b text; trx_q text; trx_t text; v numeric;
begin
  insert into auth.users(id, email) values (u_a, 'ta@t'), (u_b, 'tb@t'), (u_k, 'tk@t'), (u_o, 'to@t');
  insert into profiles(id, name, email, role, status) values
    (u_a, 'Andi', 'ta@t', 'barber', 'active'), (u_b, 'Budi', 'tb@t', 'barber', 'active'),
    (u_k, 'Kiki', 'tk@t', 'admin', 'active'), (u_o, 'Owner', 'to@t', 'owner', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('TT-A', u_a, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('TT-B', u_b, 'Budi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('TT-K', u_k, 'Kiki', 'percent', 0, 'available', 'cashier', 'BRC-001');

  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  sh_a := shift_open('{"opening_cash":100000}')->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  sh_b := shift_open('{"opening_cash":0}')->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform shift_open('{"opening_cash":0}');

  -- 1. tip negatif ditolak
  begin
    perform create_transaction('{"payment_method":"QRIS","tip_amount":-1,"items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"TT-A","qty":1,"unit_price":65000}]}');
    raise exception 'TES GAGAL: tip negatif seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  -- 2. tip untuk barber yang tidak melayani ditolak
  begin
    perform create_transaction('{"payment_method":"QRIS","tip_amount":5000,"tip_barber_id":"TT-B","items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"TT-A","qty":1,"unit_price":65000}]}');
    raise exception 'TES GAGAL: tip untuk barber yang tidak melayani seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  -- 3. tip pada transaksi produk saja ditolak
  begin
    perform create_transaction('{"payment_method":"QRIS","tip_amount":5000,"items":[{"item_type":"product","item_id":"PRD-001","item_name":"Pomade","qty":1,"unit_price":85000}]}');
    raise exception 'TES GAGAL: tip tanpa layanan seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  -- 4. tunai kurang dari total + tip ditolak
  begin
    perform create_transaction('{"payment_method":"Tunai","cash_received":70000,"tip_amount":10000,"items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"TT-A","qty":1,"unit_price":65000}]}');
    raise exception 'TES GAGAL: tunai kurang dari total + tip seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 5. QRIS 75.000 untuk layanan 65.000 -> tip 10.000 untuk Andi (default barber layanan pertama)
  r := create_transaction('{"payment_method":"QRIS","tip_amount":10000,"items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"TT-A","qty":1,"unit_price":65000}]}');
  trx_q := r->'transaction'->>'id';
  select tip_amount into v from transactions where id = trx_q and tip_barber_id = 'TT-A' and tip_shift_id = sh_a and total = 65000;
  if v is distinct from 10000 then raise exception 'TES GAGAL 5: tip QRIS tidak tercatat benar'; end if;
  if (r->'transaction'->>'cash_received')::numeric <> 75000 then raise exception 'TES GAGAL 5: uang diterima QRIS seharusnya 75000'; end if;

  -- 6. Tunai: layanan Andi + Budi, bayar 200.000, tip 5.000 untuk Budi -> kembalian 55.000
  r := create_transaction('{"payment_method":"Tunai","cash_received":200000,"tip_amount":5000,"tip_barber_id":"TT-B","items":[
      {"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"TT-A","qty":1,"unit_price":65000},
      {"item_type":"service","item_id":"SRV-002","item_name":"Fade","barber_id":"TT-B","qty":1,"unit_price":75000}]}');
  trx_t := r->'transaction'->>'id';
  if (r->'transaction'->>'change_amount')::numeric <> 55000 then raise exception 'TES GAGAL 6: kembalian % <> 55000', r->'transaction'->>'change_amount'; end if;
  if (r->'transaction'->>'total')::numeric <> 140000 then raise exception 'TES GAGAL 6: tip tidak boleh masuk total'; end if;

  -- 7. Andi melihat tip yang harus diambil (shift masih buka)
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  r := shift_pending_tips();
  if (r->>'tips_total')::numeric <> 10000 then raise exception 'TES GAGAL 7: tip Andi % <> 10000', r->>'tips_total'; end if;
  if r ? 'expected_cash' or r ? 'tips_cash' then raise exception 'TES GAGAL 7: info hitung buta bocor'; end if;

  -- 8. Andi tutup shift: modal 100.000 + tunai 65.000 (layanan Andi di trx tunai) - tip QRIS 10.000 = 155.000
  perform shift_close('{"closing_cash":155000}');
  rep := shift_report(sh_a);
  if (rep->>'expected_cash')::numeric <> 155000 then raise exception 'TES GAGAL 8: kas seharusnya Andi % <> 155000', rep->>'expected_cash'; end if;
  if (rep->>'cash_diff')::numeric <> 0 then raise exception 'TES GAGAL 8: selisih %', rep->>'cash_diff'; end if;
  if (rep->>'tips_total')::numeric <> 10000 or (rep->>'tips_noncash')::numeric <> 10000 then raise exception 'TES GAGAL 8: tip di laporan %', rep; end if;
  if (rep->>'total')::numeric <> 130000 then raise exception 'TES GAGAL 8: omzet Andi % <> 130000 (tip tidak boleh masuk)', rep->>'total'; end if;

  -- 9. Budi: modal 0 + tunai 75.000 + tip tunai 5.000 - tip diambil 5.000 = 75.000
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  perform shift_close('{"closing_cash":75000}');
  rep := shift_report(sh_b);
  if (rep->>'expected_cash')::numeric <> 75000 then raise exception 'TES GAGAL 9: kas seharusnya Budi % <> 75000', rep->>'expected_cash'; end if;

  -- 10. tip dari transaksi void tidak dihitung
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform void_transaction(trx_q, 'tes');
  rep := shift_tip_summary(sh_a);
  if (rep->>'tips_total')::numeric <> 0 then raise exception 'TES GAGAL 10: tip transaksi void masih dihitung'; end if;

  -- 11. laci tidak cukup untuk tip: seharusnya tidak negatif, kekurangan tercatat
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  sh_b := shift_open('{"opening_cash":0}')->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform create_transaction('{"payment_method":"QRIS","tip_amount":20000,"items":[{"item_type":"service","item_id":"SRV-002","item_name":"Fade","barber_id":"TT-B","qty":1,"unit_price":75000}]}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  perform shift_close('{"closing_cash":0}');
  rep := shift_report(sh_b);
  if (rep->>'expected_cash')::numeric <> 0 or (rep->>'cash_diff')::numeric <> 0 then raise exception 'TES GAGAL 11: seharusnya %, selisih %', rep->>'expected_cash', rep->>'cash_diff'; end if;
  if (rep->>'tips_unpaid')::numeric <> 20000 then raise exception 'TES GAGAL 11: tip belum terbayar % <> 20000', rep->>'tips_unpaid'; end if;

  raise notice 'Tes tip barber: SEMUA LULUS';
end $test$;
