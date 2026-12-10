-- Tes paket langganan (fitur, batas, masa aktif). Dijalankan oleh verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_b uuid := gen_random_uuid();   -- owner toko Basic
  u_u uuid := gen_random_uuid();   -- owner toko utama
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
  d jsonb; v_res jsonb; v_tid text; i int;
begin
  insert into tenants(id, slug, name, plan) values ('TNT-PK', 'paket-basic', 'Paket Basic', 'basic');
  insert into auth.users(id, email) values (u_b, 'pkb@t'), (u_u, 'pku@t');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_b, 'Owner Basic', 'pkb@t', 'owner', 'active', 'TNT-PK');
  insert into profiles(id, name, email, role, status) values (u_u, 'Owner Utama', 'pku@t', 'owner', 'active');
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('BRC-PK', 'Cabang PK', '', '', true, 'TNT-PK');
  insert into customers(id, name, phone, tenant_id) values ('CUS-PK', 'Pelanggan PK', '6281700000001', 'TNT-PK');
  insert into services(id, name, category, duration_minutes, price, is_active, tenant_id)
  values ('SRV-PK', 'Potong PK', 'Haircut', 30, 50000, true, 'TNT-PK');

  -- 1. toko utama: paket internal, semua fitur, aktif tanpa batas
  perform set_config('request.jwt.claims', json_build_object('sub', u_u)::text, true);
  d := get_all_app_data();
  if d->'plan'->>'plan' <> 'internal' or d->'plan'->>'status' <> 'active' or jsonb_array_length(d->'plan'->'locked') <> 0 then
    raise exception 'TES GAGAL 1: paket toko utama salah: %', d->'plan';
  end if;

  -- 2. toko Basic: fitur Pro/Bisnis terkunci, dengan pesan yang jelas
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  d := get_all_app_data();
  if d->'plan'->>'plan' <> 'basic' or not (d->'plan'->'locked' ? 'booking') or not (d->'plan'->'locked' ? 'permissions')
     or d->'plan'->'upgrade'->>'booking' <> 'Pro' or d->'plan'->'upgrade'->>'permissions' <> 'Bisnis'
     or (d->'plan'->'locked' ? 'pos') or (d->'plan'->>'max_staff')::int <> 3 then
    raise exception 'TES GAGAL 2: info paket Basic salah: %', d->'plan';
  end if;
  begin
    perform save_appointment(jsonb_build_object('type', 'booking', 'customer_id', 'CUS-PK', 'service_id', 'SRV-PK',
                                                'appointment_date', v_today + 1, 'appointment_time', '10:00'));
    raise exception 'TES GAGAL 2: booking tersimpan di paket Basic';
  exception when others then
    if sqlerrm not like 'Fitur Booking online belum termasuk paket Basic%Upgrade ke paket Pro%' then
      raise exception 'TES GAGAL 2: pesan booking salah: %', sqlerrm;
    end if;
  end;
  begin
    perform save_expense(jsonb_build_object('category', 'Lain', 'amount', 1000, 'description', 'x'));
    raise exception 'TES GAGAL 2: pengeluaran tersimpan di paket Basic';
  exception when others then if sqlerrm not like 'Fitur Pengeluaran%' then raise exception 'TES GAGAL 2: %', sqlerrm; end if;
  end;
  begin
    perform save_permissions('{"manager": "dashboard"}'::jsonb);
    raise exception 'TES GAGAL 2: hak akses tersimpan di paket Basic';
  exception when others then if sqlerrm not like 'Fitur Hak akses%Bisnis%' then raise exception 'TES GAGAL 2: %', sqlerrm; end if;
  end;
  if has_module('booking') or not has_module('pos') or not plan_has('dashboard') or plan_has('loyalty') then
    raise exception 'TES GAGAL 2: has_module/plan_has tidak mengikuti paket';
  end if;

  -- 3. batas staf: 3 staf aktif; yang diarsipkan tidak dihitung
  for i in 1..3 loop
    perform save_barber(jsonb_build_object('name', 'Staf ' || i, 'commission_type', 'percent', 'commission_value', 40,
                                           'status', 'available', 'staff_role', 'barber', 'branch_id', 'BRC-PK'));
  end loop;
  begin
    perform save_barber(jsonb_build_object('name', 'Staf 4', 'commission_type', 'percent', 'commission_value', 40,
                                           'status', 'available', 'staff_role', 'barber', 'branch_id', 'BRC-PK'));
    raise exception 'TES GAGAL 3: staf ke-4 tersimpan di paket Basic';
  exception when others then if sqlerrm not like 'Paket toko Anda hanya mencakup 3 staf%' then raise exception 'TES GAGAL 3: %', sqlerrm; end if;
  end;
  update barbers set archived_at = now_wib() where tenant_id = 'TNT-PK' and name = 'Staf 1';
  perform save_barber(jsonb_build_object('name', 'Staf 4', 'commission_type', 'percent', 'commission_value', 40,
                                         'status', 'available', 'staff_role', 'barber', 'branch_id', 'BRC-PK'));

  -- 4. batas cabang: 1 cabang aktif; tambahan cabang membuka batas
  begin
    perform save_branch('{"name": "Cabang Dua"}'::jsonb);
    raise exception 'TES GAGAL 4: cabang ke-2 tersimpan di paket Basic';
  exception when others then if sqlerrm not like 'Paket toko Anda hanya mencakup 1 cabang%' then raise exception 'TES GAGAL 4: %', sqlerrm; end if;
  end;
  perform save_branch('{"id": "BRC-PK", "name": "Cabang PK Baru"}'::jsonb);   -- ubah cabang yang ada tetap boleh
  update tenants set extra_branches = 1 where id = 'TNT-PK';
  perform save_branch('{"name": "Cabang Dua"}'::jsonb);

  -- 5. booking publik toko Basic: tidak tersedia
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.headers', '{"x-barbersync-toko": "paket-basic"}', true);
  if (public_booking_options()->>'booking_enabled')::boolean then
    raise exception 'TES GAGAL 5: booking publik aktif di paket Basic';
  end if;
  begin
    perform public_create_booking(jsonb_build_object('name', 'Tamu', 'phone', '081700000009', 'service_id', 'SRV-PK',
                                                     'barber_id', 'x', 'date', v_today + 1, 'time', '10:00'));
    raise exception 'TES GAGAL 5: booking publik diterima di paket Basic';
  exception when others then if sqlerrm not like 'Booking online belum tersedia%' then raise exception 'TES GAGAL 5: %', sqlerrm; end if;
  end;
  perform set_config('request.headers', '', true);

  -- 6. masa tenggang: semua tetap berjalan; lewat tenggang: hanya baca
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  update tenants set plan_until = v_today - 3 where id = 'TNT-PK';
  if tenant_plan_status('TNT-PK') <> 'grace' then raise exception 'TES GAGAL 6: status bukan grace'; end if;
  perform save_customer('{"name": "Pelanggan Tenggang", "phone": "6281700000002"}'::jsonb);
  update tenants set plan_until = v_today - 8 where id = 'TNT-PK';
  if tenant_plan_status('TNT-PK') <> 'expired' then raise exception 'TES GAGAL 6: status bukan expired'; end if;
  begin
    perform save_customer('{"name": "Pelanggan Habis", "phone": "6281700000003"}'::jsonb);
    raise exception 'TES GAGAL 6: data tersimpan saat langganan habis';
  exception when others then if sqlerrm not like 'Masa langganan toko ini sudah berakhir%' then raise exception 'TES GAGAL 6: %', sqlerrm; end if;
  end;
  d := get_all_app_data();   -- tetap bisa dilihat
  if d->'plan'->>'status' <> 'expired' or jsonb_array_length(d->'customers') < 2 then
    raise exception 'TES GAGAL 6: data tidak bisa dilihat saat langganan habis';
  end if;
  perform payroll_rows(to_char(v_today, 'YYYY-MM'));   -- laporan gaji tetap bisa dibuka
  update tenants set plan_until = null where id = 'TNT-PK';

  -- 7. platform: toko baru masa coba Pro 14 hari; atur paket; validasi
  perform set_config('request.jwt.claims', '', true);
  insert into auth.users(id, email) values ('00000000-0000-0000-0000-0000000000a7', 'pkn@t');
  v_res := platform_create_tenant(jsonb_build_object('slug', 'paket-baru', 'name', 'Paket Baru',
             'owner_id', '00000000-0000-0000-0000-0000000000a7', 'owner_name', 'Owner Baru', 'owner_email', 'pkn@t'));
  v_tid := v_res->>'tenant_id';
  if not exists (select 1 from tenants where id = v_tid and plan = 'pro' and is_trial and plan_until = v_today + 14) then
    raise exception 'TES GAGAL 7: toko baru tidak mendapat masa coba Pro 14 hari';
  end if;
  perform platform_set_tenant_plan(jsonb_build_object('tenant_id', v_tid, 'plan', 'bisnis', 'plan_until', (v_today + 30)::text,
             'is_trial', false, 'extra_staff', 2, 'discount_pct', 50, 'plan_note', '10 toko pertama'));
  if not exists (select 1 from tenants where id = v_tid and plan = 'bisnis' and not is_trial and plan_until = v_today + 30
                   and extra_staff = 2 and discount_pct = 50) then
    raise exception 'TES GAGAL 7: platform_set_tenant_plan tidak menyimpan';
  end if;
  if not exists (select 1 from activity_logs where tenant_id = v_tid and action = 'SET_PLAN') then
    raise exception 'TES GAGAL 7: perubahan paket tidak tercatat';
  end if;
  if not exists (select 1 from jsonb_array_elements(platform_list_tenants()) x
                  where x->>'id' = v_tid and x->>'plan' = 'bisnis' and x->>'plan_status' = 'active' and (x->>'discount_pct')::int = 50) then
    raise exception 'TES GAGAL 7: daftar toko tidak memuat paket';
  end if;
  if jsonb_array_length(platform_list_plans()) <> 4 then raise exception 'TES GAGAL 7: daftar paket salah'; end if;
  begin
    perform platform_set_tenant_plan(jsonb_build_object('tenant_id', v_tid, 'plan', 'emas'));
    raise exception 'TES GAGAL 7: paket tak dikenal diterima';
  exception when others then if sqlerrm <> 'Paket tidak dikenal.' then raise exception 'TES GAGAL 7: %', sqlerrm; end if;
  end;
  begin
    perform platform_set_tenant_plan(jsonb_build_object('tenant_id', v_tid, 'plan', 'pro', 'is_trial', true));
    raise exception 'TES GAGAL 7: masa coba tanpa tanggal diterima';
  exception when others then if sqlerrm not like 'Masa coba harus%' then raise exception 'TES GAGAL 7: %', sqlerrm; end if;
  end;
  begin
    perform platform_set_tenant_plan(jsonb_build_object('tenant_id', v_tid, 'plan', 'pro', 'plan_until', 'besok'));
    raise exception 'TES GAGAL 7: tanggal tidak valid diterima';
  exception when others then if sqlerrm not like 'Isian tanggal%' then raise exception 'TES GAGAL 7: %', sqlerrm; end if;
  end;

  -- 8. pengguna aplikasi tidak bisa memanggil fungsi paket internal / platform
  if has_function_privilege('authenticated', 'platform_set_tenant_plan(jsonb)', 'execute')
     or has_function_privilege('anon', 'tenant_plan_info()', 'execute')
     or has_table_privilege('authenticated', 'plans', 'update')
     or has_table_privilege('anon', 'platform_settings', 'select') then
    raise exception 'TES GAGAL 8: fungsi/tabel paket terbuka untuk pengguna aplikasi';
  end if;

  raise notice 'Tes paket langganan: SEMUA LULUS';
end $test$;
