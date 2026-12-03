-- Tes skenario shift + laci kas per barber.
-- Dijalankan otomatis oleh supabase/verify/verify.sh pada database uji sementara.
-- Gagal = exception dengan pesan "TES GAGAL: ...".
do $test$
declare
  u_owner uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  u_kasir uuid := gen_random_uuid(); u_c uuid := gen_random_uuid();
  r jsonb; rep jsonb; err text; trx1 text; trx2 text; sh_a text; sh_b text; v numeric;

begin
  -- ---------- data dasar ----------
  insert into auth.users(id, email) values (u_owner, 'owner@t'), (u_a, 'a@t'), (u_b, 'b@t'), (u_kasir, 'k@t'), (u_c, 'c@t');
  insert into profiles(id, name, email, role, status) values
    (u_owner, 'Owner', 'owner@t', 'owner', 'active'), (u_a, 'Andi', 'a@t', 'barber', 'active'),
    (u_b, 'Budi', 'b@t', 'barber', 'active'), (u_kasir, 'Kiki', 'k@t', 'admin', 'active'),
    (u_c, 'Caca', 'c@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('T-A', u_a, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('T-B', u_b, 'Budi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('T-K', u_kasir, 'Kiki', 'percent', 0, 'available', 'cashier', 'BRC-001'),
    ('T-C', u_c, 'Caca', 'percent', 40, 'available', 'barber', 'BRC-001');

  -- ---------- 1. transaksi ditolak bila pemroses belum buka shift ----------
  perform set_config('request.jwt.claims', json_build_object('sub', u_kasir)::text, true);
  begin
    perform create_transaction('{"payment_method":"Tunai","cash_received":100000,"items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"T-A","qty":1,"unit_price":65000}]}');
    raise exception 'TES GAGAL: transaksi tanpa shift pemroses seharusnya ditolak';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Anda belum buka shift%' then raise exception 'TES GAGAL 1: pesan tak terduga: %', sqlerrm; end if;
  end;

  -- owner yang tidak terdaftar sebagai staf juga ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', u_owner)::text, true);
  begin
    perform create_transaction('{"payment_method":"Tunai","cash_received":100000,"items":[{"item_type":"product","item_id":"PRD-001","item_name":"Pomade","qty":1,"unit_price":85000}]}');
    raise exception 'TES GAGAL: owner non-staf seharusnya ditolak';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Akun Anda belum terdaftar sebagai staf%' then raise exception 'TES GAGAL 1b: %', sqlerrm; end if;
  end;

  -- ---------- 2. buka shift wajib modal awal ----------
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform shift_open('{}');
    raise exception 'TES GAGAL: buka shift tanpa modal awal seharusnya ditolak';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  r := shift_open('{"opening_cash":100000}');  sh_a := r->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  r := shift_open('{"opening_cash":50000}');   sh_b := r->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_kasir)::text, true);
  perform shift_open('{"opening_cash":0}');

  -- ---------- 3. barber yang melayani wajib sedang buka shift ----------
  begin
    perform create_transaction('{"payment_method":"Tunai","cash_received":100000,"items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"T-C","qty":1,"unit_price":65000}]}');
    raise exception 'TES GAGAL: layanan oleh barber tanpa shift seharusnya ditolak';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Caca belum buka shift%' then raise exception 'TES GAGAL 3: %', sqlerrm; end if;
  end;

  -- ---------- 4. kasir memproses: layanan Andi + produk (tunai) -> semua ke laci Andi ----------
  r := create_transaction('{"payment_method":"Tunai","cash_received":200000,"items":[
      {"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"T-A","qty":1,"unit_price":65000},
      {"item_type":"product","item_id":"PRD-001","item_name":"Pomade","barber_id":"","qty":1,"unit_price":85000}]}');
  trx1 := r->'transaction'->>'id';
  if (select count(*) from transaction_items where transaction_id = trx1 and shift_id = sh_a) <> 2 then
    raise exception 'TES GAGAL 4: layanan & produk seharusnya masuk laci Andi';
  end if;

  -- ---------- 5. layanan Andi + Budi, diskon total 10.000, QRIS -> dibagi proporsional ----------
  r := create_transaction('{"payment_method":"QRIS","discount_total":10000,"items":[
      {"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"T-A","qty":1,"unit_price":65000},
      {"item_type":"service","item_id":"SRV-002","item_name":"Fade","barber_id":"T-B","qty":1,"unit_price":75000}]}');
  trx2 := r->'transaction'->>'id';
  select sum(net_amount) into v from transaction_items where transaction_id = trx2;
  if v <> 130000 then raise exception 'TES GAGAL 5: total bagian laci % <> total transaksi 130000', v; end if;
  if (select shift_id from transaction_items where transaction_id = trx2 and barber_id = 'T-B') <> sh_b then
    raise exception 'TES GAGAL 5: layanan Budi seharusnya masuk laci Budi';
  end if;

  -- ---------- 6. hitung buta: Andi tidak bisa lihat laporan shift yang masih buka ----------
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform shift_report(sh_a);
    raise exception 'TES GAGAL: barber seharusnya tidak bisa melihat laporan shift terbuka';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform shift_close('{}');
    raise exception 'TES GAGAL: tutup shift tanpa hitung kas seharusnya ditolak';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- Andi: modal 100.000 + tunai 150.000 = seharusnya 250.000; dihitung 245.000 -> selisih -5.000
  perform shift_close('{"closing_cash":245000}');
  rep := shift_report(sh_a);
  if (rep->>'expected_cash')::numeric <> 250000 then raise exception 'TES GAGAL 6: kas seharusnya % <> 250000', rep->>'expected_cash'; end if;
  if (rep->>'cash_diff')::numeric <> -5000 then raise exception 'TES GAGAL 6: selisih % <> -5000', rep->>'cash_diff'; end if;
  if (rep->>'trx_count')::int <> 2 then raise exception 'TES GAGAL 6: jumlah transaksi % <> 2', rep->>'trx_count'; end if;
  if (rep->>'total')::numeric <> 150000 + (select net_amount from transaction_items where transaction_id = trx2 and barber_id = 'T-A') then
    raise exception 'TES GAGAL 6: omzet laci Andi salah: %', rep->>'total';
  end if;
  if jsonb_array_length(rep->'by_method') <> 2 then raise exception 'TES GAGAL 6: rincian metode bayar: %', rep->'by_method'; end if;

  -- setelah tutup shift, Andi tidak bisa lagi dicatat melayani
  perform set_config('request.jwt.claims', json_build_object('sub', u_kasir)::text, true);
  begin
    perform create_transaction('{"payment_method":"Tunai","cash_received":100000,"items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"T-A","qty":1,"unit_price":65000}]}');
    raise exception 'TES GAGAL: layanan oleh barber yang sudah tutup shift seharusnya ditolak';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- ---------- 7. transaksi yang di-void tidak dihitung ----------
  perform set_config('request.jwt.claims', json_build_object('sub', u_owner)::text, true);
  perform void_transaction(trx2, 'tes void');
  rep := shift_report(sh_b);           -- owner boleh melihat shift yang masih buka
  if (rep->>'total')::numeric <> 0 then raise exception 'TES GAGAL 7: transaksi void masih dihitung: %', rep->>'total'; end if;
  if (rep->>'expected_cash')::numeric <> 50000 then raise exception 'TES GAGAL 7: kas seharusnya Budi % <> 50000', rep->>'expected_cash'; end if;

  -- ---------- 8. pengaturan wajib shift tidak bisa dimatikan ----------
  begin
    perform set_shift_required(false);
    raise exception 'TES GAGAL: kewajiban shift seharusnya tidak bisa dimatikan';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  raise notice 'Tes shift & laci kas: SEMUA LULUS';
end $test$;
