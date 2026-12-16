-- Tes absensi & uang harian (jadwal bulanan, status harian, toleransi, rekap, koreksi, gaji, akses).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid(); u_a uuid := gen_random_uuid();
  u_b uuid := gen_random_uuid(); u_ob uuid := gen_random_uuid();
  m text := '2025-03'; r jsonb; s jsonb; d record; v_cfg jsonb; n int;
begin
  insert into auth.users(id, email) values (u_o, 'ato@t'), (u_m, 'atm@t'), (u_a, 'ata@t'), (u_b, 'atb@t'), (u_ob, 'atob@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'ato@t', 'owner', 'active'), (u_m, 'Manajer', 'atm@t', 'manager', 'active'),
    (u_a, 'Adi', 'ata@t', 'barber', 'active'), (u_b, 'Budi', 'atb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('AT-A', u_a, 'Adi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('AT-B', u_b, 'Budi', 'percent', 40, 'available', 'barber', 'BRC-001');

  -- 1. aturan bawaan: mati, Shift 1 & 2 sesuai ketentuan
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  v_cfg := attendance_settings();
  if (v_cfg->>'enabled')::boolean then raise exception 'TES GAGAL 1: bawaan seharusnya mati'; end if;
  if (select count(*) from jsonb_array_elements(v_cfg->'shift_types') x
       where (x->>'code' = 'S1' and x->>'start' = '10:00' and x->>'end' = '21:00' and (x->>'break_minutes')::int = 180)
          or (x->>'code' = 'S2' and x->>'start' = '13:00' and x->>'end' = '21:00' and (x->>'break_minutes')::int = 0)) <> 2 then
    raise exception 'TES GAGAL 1: jenis shift bawaan salah: %', v_cfg->'shift_types';
  end if;

  -- 2. validasi aturan & hanya Owner
  begin
    perform save_attendance_settings(jsonb_build_object('enabled', true, 'shift_types', v_cfg->'shift_types', 'daily_allowance', 10000,
      'leave_quota', 4, 'light_max', 60, 'late_max', 15, 'light_tolerance', 2, 'offtime_limit', 3));
    raise exception 'TES GAGAL 2: batas telat ringan >= batas telat seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform save_attendance_settings(v_cfg || jsonb_build_object('enabled', true));
    raise exception 'TES GAGAL 2: manager seharusnya tidak bisa mengubah aturan';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_attendance_settings(jsonb_build_object('enabled', true, 'shift_types', v_cfg->'shift_types', 'daily_allowance', 10000,
    'leave_quota', 4, 'light_max', 15, 'late_max', 60, 'light_tolerance', 2, 'offtime_limit', 3));
  if not (attendance_settings()->>'enabled')::boolean then raise exception 'TES GAGAL 2: aturan tidak tersimpan'; end if;

  -- 3. jadwal bulanan: hanya Owner; sakit wajib catatan
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform save_barber_roster(jsonb_build_object('barber_id', 'AT-A', 'days', jsonb_build_array(jsonb_build_object('date', m || '-03', 'kind', 'shift', 'shift_code', 'S1'))));
    raise exception 'TES GAGAL 3: manager seharusnya tidak bisa mengubah jadwal';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  begin
    perform save_barber_roster(jsonb_build_object('barber_id', 'AT-A', 'days', jsonb_build_array(jsonb_build_object('date', m || '-13', 'kind', 'sick'))));
    raise exception 'TES GAGAL 3: sakit tanpa catatan seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform save_barber_roster(jsonb_build_object('barber_id', 'AT-A', 'days', (
    select jsonb_agg(x) from (
      select jsonb_build_object('date', m || '-' || lpad(g::text, 2, '0'), 'kind', 'shift', 'shift_code', case when g = 5 then 'S2' else 'S1' end) x
        from unnest(array[3, 4, 5, 6, 7, 8, 10, 11, 12]) g
      union all
      select jsonb_build_object('date', m || '-' || lpad(g::text, 2, '0'), 'kind', 'off') from unnest(array[1, 2, 9, 16, 23]) g
      union all
      select jsonb_build_object('date', m || '-13', 'kind', 'sick', 'note', 'Surat dokter klinik A')) z)));
  if (select count(*) from barber_rosters where barber_id = 'AT-A') <> 15 then raise exception 'TES GAGAL 3: jumlah jadwal salah'; end if;

  -- data absen (check-in / check-out)
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, closed_at, duration_minutes, forgot_close)
  select 'AT-SH-' || x.dd, 'AT-A', 'BRC-001', (m || '-' || x.dd)::date,
         ((m || '-' || x.dd || ' ' || x.i)::timestamp at time zone 'Asia/Jakarta'),
         ((m || '-' || x.dd || ' ' || x.o)::timestamp at time zone 'Asia/Jakarta'), 0, x.f
    from (values ('03', '10:00', '21:00', false),   -- tepat waktu
                 ('04', '10:05', '21:00', false),   -- telat ringan ke-1
                 ('05', '13:00', '20:50', false),   -- Shift 2, pulang cepat 10 -> telat ringan ke-2
                 ('06', '10:10', '21:00', false),   -- telat ringan ke-3 -> tidak tepat waktu
                 ('07', '10:30', '21:00', false),   -- telat
                 ('08', '11:30', '21:00', false),   -- > 60 menit -> tidak hadir
                 ('11', '10:00', '10:00', true),    -- lupa absen pulang
                 ('12', '10:20', '20:55', false),   -- 20 + 5 = 25 -> telat
                 ('14', '10:00', '21:00', false)    -- masuk tanpa jadwal
         ) x(dd, i, o, f);

  -- 4. status harian
  for d in select * from attendance_days('AT-A', m) loop
    if (d.day, d.status) not in (
        ((m||'-01')::date, 'off'), ((m||'-02')::date, 'off'), ((m||'-03')::date, 'on_time'), ((m||'-04')::date, 'light'),
        ((m||'-05')::date, 'light'), ((m||'-06')::date, 'light_over'), ((m||'-07')::date, 'late'), ((m||'-08')::date, 'absent'),
        ((m||'-09')::date, 'off'), ((m||'-10')::date, 'absent'), ((m||'-11')::date, 'on_time'), ((m||'-12')::date, 'late'),
        ((m||'-13')::date, 'sick'), ((m||'-16')::date, 'off'), ((m||'-23')::date, 'off'))
       and not (d.status = 'unscheduled' and d.kind = '') then
      raise exception 'TES GAGAL 4: status tanggal % = % (telat %, pulang cepat %)', d.day, d.status, d.late_min, d.early_min;
    end if;
  end loop;
  select * into d from attendance_days('AT-A', m) x where x.day = (m || '-05')::date;
  if d.early_min <> 10 or d.violation_min <> 10 or d.light_seq <> 2 or d.allowance <> 10000 then
    raise exception 'TES GAGAL 4: hitungan pulang cepat salah: %', row_to_json(d);
  end if;
  select * into d from attendance_days('AT-A', m) x where x.day = (m || '-11')::date;
  if not d.no_checkout or d.allowance <> 0 then raise exception 'TES GAGAL 4: lupa absen pulang seharusnya tanpa uang harian'; end if;

  -- 5. rekap bulanan & peringatan
  s := attendance_summary('AT-A', m);
  if (s->>'scheduled_days')::int <> 9 or (s->>'present_days')::int <> 8 or (s->>'off_days')::int <> 5 or (s->>'sick_days')::int <> 1
     or (s->>'light_total')::int <> 3 or (s->>'light_tolerated')::int <> 2 or (s->>'late')::int <> 2 or (s->>'absent')::int <> 2
     or (s->>'not_on_time')::int <> 5 or (s->>'allowance_total')::numeric <> 30000 or (s->>'unscheduled_worked')::int <> 1
     or not (s->>'warn_not_on_time')::boolean or not (s->>'warn_leave')::boolean or (s->>'leave_over')::int <> 1 then
    raise exception 'TES GAGAL 5: rekap salah: %', s;
  end if;

  -- 6. akses: barber hanya dirinya; manager semua
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  r := attendance_month(m, 'AT-A');
  if jsonb_array_length(r->'barbers') <> 1 or r->'barbers'->0->>'barber_id' <> 'AT-B' then
    raise exception 'TES GAGAL 6: barber melihat absensi orang lain: %', r->'barbers';
  end if;
  if exists (select 1 from jsonb_array_elements((roster_month(m))->'rows') x where x->>'barber_id' = 'AT-A') then
    raise exception 'TES GAGAL 6: barber melihat jadwal bulanan orang lain';
  end if;
  begin
    perform shift_edit_history(m, 'AT-A');
    raise exception 'TES GAGAL 6: barber melihat riwayat koreksi orang lain';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  r := attendance_month(m, 'AT-A');
  if r->'barbers'->0->>'barber_id' <> 'AT-A' or jsonb_array_length(r->'barbers'->0->'days') <> 31 then
    raise exception 'TES GAGAL 6: manager seharusnya melihat detail harian Adi';
  end if;

  -- 7. koreksi jam: alasan wajib, jam lama tersimpan, rekap ikut berubah
  begin
    perform shift_update(jsonb_build_object('id', 'AT-SH-08', 'shift_date', m || '-08', 'open_time', '10:00', 'close_time', '21:00'));
    raise exception 'TES GAGAL 7: koreksi tanpa alasan seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform shift_update(jsonb_build_object('id', 'AT-SH-08', 'shift_date', m || '-08', 'open_time', '10:00', 'close_time', '21:00',
    'note', 'Lupa absen, sudah datang jam 10 (cek CCTV)'));
  if not exists (select 1 from barber_shift_edits where shift_id = 'AT-SH-08' and reason like 'Lupa absen%' and edited_by = u_m
                   and to_char(old_open at time zone 'Asia/Jakarta', 'HH24:MI') = '11:30'
                   and to_char(new_open at time zone 'Asia/Jakarta', 'HH24:MI') = '10:00') then
    raise exception 'TES GAGAL 7: riwayat koreksi tidak tersimpan lengkap';
  end if;
  if (select status from attendance_days('AT-A', m) x where x.day = (m || '-08')::date) <> 'on_time' then
    raise exception 'TES GAGAL 7: status setelah koreksi seharusnya tepat waktu';
  end if;
  if jsonb_array_length(shift_edit_history(m, 'AT-A')) <> 1 then raise exception 'TES GAGAL 7: riwayat koreksi tidak tampil'; end if;

  -- 8. gaji: uang harian ikut total dan bisa dicairkan
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  r := payroll_calc('AT-A', m);
  if (r->>'allowance')::numeric <> 40000 or (r->>'remaining_allowance')::numeric <> 40000 or (r->>'total')::numeric < 40000 then
    raise exception 'TES GAGAL 8: uang harian di gaji salah: %', r;
  end if;
  r := payroll_split('AT-A', m)->0;
  if (r->>'allowance')::numeric <> 40000 then raise exception 'TES GAGAL 8: uang harian per cabang salah: %', r; end if;
  begin
    perform create_commission_payout(jsonb_build_object('barber_id', 'AT-A', 'period_month', m, 'allowance_amount', 50000, 'status', 'paid'));
    raise exception 'TES GAGAL 8: pencairan melebihi hak seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform create_commission_payout(jsonb_build_object('barber_id', 'AT-A', 'period_month', m, 'allowance_amount', 40000, 'status', 'paid'));
  r := payroll_calc('AT-A', m);
  if (r->>'remaining_allowance')::numeric <> 0 or (r->>'paid')::numeric <> 40000 then
    raise exception 'TES GAGAL 8: uang harian yang dicairkan tidak tercatat: %', r;
  end if;

  -- 9. fitur dimatikan: tidak ada uang harian
  perform save_attendance_settings(jsonb_build_object('enabled', false, 'shift_types', v_cfg->'shift_types', 'daily_allowance', 10000,
    'leave_quota', 4, 'light_max', 15, 'late_max', 60, 'light_tolerance', 2, 'offtime_limit', 3));
  if (payroll_calc('AT-A', m)->>'allowance')::numeric <> 0
     or (select coalesce(sum(allowance), 0) from attendance_days('AT-A', m)) <> 0 then
    raise exception 'TES GAGAL 9: fitur mati seharusnya tanpa uang harian';
  end if;

  -- 10. toko lain tidak melihat dan tidak bisa mengubah
  insert into tenants(id, slug, name) values ('TNT-AT', 'uji-absensi', 'Uji Absensi');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_ob, 'Owner Lain', 'atob@t', 'owner', 'active', 'TNT-AT');
  perform set_config('request.jwt.claims', json_build_object('sub', u_ob)::text, true);
  if exists (select 1 from jsonb_array_elements(attendance_month(m)->'barbers') x where x->>'barber_id' like 'AT-%')
     or exists (select 1 from jsonb_array_elements(roster_month(m)->'rows') x where x->>'barber_id' like 'AT-%') then
    raise exception 'TES GAGAL 10: data absensi toko lain bocor';
  end if;
  begin
    perform save_barber_roster(jsonb_build_object('barber_id', 'AT-A', 'days', jsonb_build_array(jsonb_build_object('date', m || '-20', 'kind', 'off'))));
    raise exception 'TES GAGAL 10: toko lain bisa mengubah jadwal';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  if (attendance_settings()->>'enabled')::boolean then raise exception 'TES GAGAL 10: aturan toko lain ikut terbaca'; end if;
  raise notice 'Tes absensi & uang harian: SEMUA LULUS';
end $test$;
