-- Tes toko satu cabang: staf tanpa cabang tugas otomatis bekerja di cabang satu-satunya.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_k uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  v_items text := '[{"item_type":"service","item_id":"SB-SRV","item_name":"Potong","barber_id":"SB-B","qty":1,"unit_price":50000}]';
  t1 text;
begin
  insert into tenants(id, slug, name, plan) values ('TNT-SB', 'satu-cabang', 'Satu Cabang', 'pro');
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('SB-1', 'Cabang Satu', '', '', true, 'TNT-SB');
  insert into auth.users(id, email) values (u_k, 'sbk@t'), (u_b, 'sbb@t');
  insert into profiles(id, name, email, role, status, tenant_id) values
    (u_k, 'Kasir SB', 'sbk@t', 'admin', 'active', 'TNT-SB'), (u_b, 'Barber SB', 'sbb@t', 'barber', 'active', 'TNT-SB');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id, tenant_id) values
    ('SB-K', u_k, 'Kasir SB', 'percent', 0, 'available', 'cashier', null, 'TNT-SB'),
    ('SB-B', u_b, 'Barber SB', 'percent', 40, 'available', 'barber', null, 'TNT-SB');
  insert into services(id, name, category, duration_minutes, price, is_active, tenant_id)
    values ('SB-SRV', 'Potong', 'Haircut', 30, 50000, true, 'TNT-SB');

  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);

  -- 1. satu cabang aktif: cabang tugas = cabang itu
  if single_active_branch() is distinct from 'SB-1' then raise exception 'TES GAGAL 1: %', single_active_branch(); end if;
  if my_work_branch() is distinct from 'SB-1' then raise exception 'TES GAGAL 1: cabang tugas %', my_work_branch(); end if;

  -- 2. shift dan transaksi tercatat di cabang itu
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  perform shift_open('{"opening_cash":0}');   -- barber membuka shift sendiri
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform shift_open('{"opening_cash":0}');
  if exists (select 1 from barber_shifts where barber_id in ('SB-K', 'SB-B') and closed_at is null and branch_id is distinct from 'SB-1')
     or (select count(*) from barber_shifts where barber_id in ('SB-K', 'SB-B') and closed_at is null) <> 2 then
    raise exception 'TES GAGAL 2: cabang shift';
  end if;
  t1 := create_transaction(('{"payment_method":"QRIS","items":' || v_items || '}')::jsonb)->'transaction'->>'id';
  if (select branch_id from transactions where id = t1) is distinct from 'SB-1' then raise exception 'TES GAGAL 2: cabang transaksi'; end if;
  perform shift_close('{"closing_cash":0}');

  -- 3. toko dengan dua cabang aktif: tetap wajib ditugaskan
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('SB-2', 'Cabang Dua', '', '', true, 'TNT-SB');
  if single_active_branch() is not null or my_work_branch() is not null then
    raise exception 'TES GAGAL 3: dua cabang tidak boleh memilih otomatis';
  end if;
  perform shift_open('{"opening_cash":0}');
  begin
    perform create_transaction(('{"payment_method":"QRIS","items":' || v_items || '}')::jsonb);
    raise exception 'TES GAGAL 3: transaksi tanpa cabang tugas diterima';
  exception when others then
    if sqlerrm not like 'Akun Anda belum ditugaskan ke cabang%' then raise exception 'TES GAGAL 3: %', sqlerrm; end if;
  end;

  -- 4. cabang kedua nonaktif lagi: kembali otomatis
  update branches set is_active = false where id = 'SB-2';
  if my_work_branch() is distinct from 'SB-1' then raise exception 'TES GAGAL 4: %', my_work_branch(); end if;

  -- 5. fungsi tidak terbuka untuk pengguna anonim
  perform set_config('request.jwt.claims', '', true);
  if exists (select 1 from pg_proc where proname = 'single_active_branch' and has_function_privilege('anon', oid, 'execute')) then
    raise exception 'TES GAGAL 5: single_active_branch terbuka untuk anon';
  end if;

  raise notice 'Tes satu cabang otomatis: SEMUA LULUS';
end $test$;
