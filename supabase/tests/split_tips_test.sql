-- Tes tip dibagi ke beberapa barber dalam satu transaksi.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_c uuid := gen_random_uuid();
  r jsonb; sh_a text; sh_b text; v_items text;
begin
  insert into auth.users(id, email) values (u_a, 'pa@t'), (u_b, 'pb@t'), (u_c, 'pc@t');
  insert into profiles(id, name, email, role, status) values
    (u_a, 'Andi', 'pa@t', 'barber', 'active'), (u_b, 'Budi', 'pb@t', 'barber', 'active'), (u_c, 'Caca', 'pc@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('PT-A', u_a, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('PT-B', u_b, 'Budi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('PT-C', u_c, 'Caca', 'percent', 40, 'available', 'barber', 'BRC-001');
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  sh_b := shift_open('{"opening_cash":0}')->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_c)::text, true);
  perform shift_open('{"opening_cash":0}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  sh_a := shift_open('{"opening_cash":0}')->>'id';
  update services set price = 40000 where id = 'SRV-002';
  v_items := '[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"PT-A","qty":1,"unit_price":65000},
               {"item_type":"service","item_id":"SRV-002","item_name":"Beard","barber_id":"PT-B","qty":1,"unit_price":40000}]';

  -- 1. penerima yang tidak melayani ditolak
  begin
    perform create_transaction(('{"payment_method":"QRIS","tips":[{"barber_id":"PT-A","amount":5000},{"barber_id":"PT-C","amount":5000}],"items":' || v_items || '}')::jsonb);
    raise exception 'TES GAGAL 1: tip untuk barber yang tidak melayani diterima';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Penerima tip harus barber%' then raise exception 'TES GAGAL 1: pesan tak terduga: %', sqlerrm; end if;
  end;
  -- 2. barber yang sama dua kali ditolak
  begin
    perform create_transaction(('{"payment_method":"QRIS","tips":[{"barber_id":"PT-A","amount":5000},{"barber_id":"PT-A","amount":5000}],"items":' || v_items || '}')::jsonb);
    raise exception 'TES GAGAL 2: penerima ganda diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  -- 3. tunai kurang dari total + semua tip ditolak (105.000 + 15.000)
  begin
    perform create_transaction(('{"payment_method":"Tunai","cash_received":115000,"tips":[{"barber_id":"PT-A","amount":10000},{"barber_id":"PT-B","amount":5000}],"items":' || v_items || '}')::jsonb);
    raise exception 'TES GAGAL 3: tunai kurang diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 4. QRIS: tip 10.000 untuk Andi, 5.000 untuk Budi, 0 diabaikan
  r := create_transaction(('{"payment_method":"QRIS","tips":[{"barber_id":"PT-A","amount":10000},{"barber_id":"PT-B","amount":5000}],"items":' || v_items || '}')::jsonb);
  if (r->'transaction'->>'tip_amount')::numeric <> 15000 then raise exception 'TES GAGAL 4: total tip %', r->'transaction'->>'tip_amount'; end if;
  if (r->'transaction'->>'total')::numeric <> 105000 then raise exception 'TES GAGAL 4: tip tidak boleh masuk total'; end if;
  if (r->'transaction'->>'cash_received')::numeric <> 120000 then raise exception 'TES GAGAL 4: diterima %', r->'transaction'->>'cash_received'; end if;
  if jsonb_array_length(r->'transaction'->'tips') <> 2 then raise exception 'TES GAGAL 4: daftar tip %', r->'transaction'->'tips'; end if;
  if (select tips from transactions where id = r->'transaction'->>'id') @> jsonb_build_array(jsonb_build_object('barber_id', 'PT-B', 'amount', 5000, 'shift_id', sh_b)) is not true then
    raise exception 'TES GAGAL 4: tip Budi tidak tercatat ke shift Budi';
  end if;

  -- 5. Tunai: hanya Budi mendapat tip 2.000 (Andi 0 diabaikan)
  r := create_transaction(('{"payment_method":"Tunai","cash_received":110000,"tips":[{"barber_id":"PT-A","amount":0},{"barber_id":"PT-B","amount":2000}],"items":' || v_items || '}')::jsonb);
  if (r->'transaction'->>'change_amount')::numeric <> 3000 then raise exception 'TES GAGAL 5: kembalian %', r->'transaction'->>'change_amount'; end if;
  if r->'transaction'->>'tip_barber_id' <> 'PT-B' then raise exception 'TES GAGAL 5: penerima utama %', r->'transaction'->>'tip_barber_id'; end if;

  -- 6. ringkasan tip per shift
  if (shift_tip_summary(sh_a)->>'tips_total')::numeric <> 10000 then raise exception 'TES GAGAL 6: tip Andi %', shift_tip_summary(sh_a); end if;
  if (shift_tip_summary(sh_b)->>'tips_total')::numeric <> 7000 or (shift_tip_summary(sh_b)->>'tips_cash')::numeric <> 2000 then
    raise exception 'TES GAGAL 6: tip Budi %', shift_tip_summary(sh_b);
  end if;
  if (shift_pending_tips()->>'tips_total')::numeric <> 10000 then raise exception 'TES GAGAL 6: tip tertunda Andi'; end if;

  -- 7. komisi tetap per barber, tidak dipengaruhi tip
  if (select sum(commission_amount) from transaction_items where barber_id = 'PT-A') <> 52000 then raise exception 'TES GAGAL 7: komisi Andi'; end if;
  if (select sum(commission_amount) from transaction_items where barber_id = 'PT-B') <> 32000 then raise exception 'TES GAGAL 7: komisi Budi'; end if;
  raise notice 'Tes tip dibagi: SEMUA LULUS';
end $test$;
