-- Tes cabang wajib diisi untuk hari kerja di jadwal mingguan.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare u_o uuid := gen_random_uuid();
begin
  insert into branches(id, name, address, phone, is_active) values ('SR-2', 'Cabang Dua', '', '', true);
  insert into auth.users(id, email) values (u_o, 'sr@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'sr@t', 'owner', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('SR-A', null, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001');
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);

  -- 1. hari kerja tanpa cabang ditolak
  begin
    perform save_barber_schedule(jsonb_build_object('barber_id', 'SR-A', 'days', jsonb_build_array(
      jsonb_build_object('weekday', 1, 'is_working', true, 'start_time', '10:00', 'end_time', '18:00', 'branch_id', ''))));
    raise exception 'TES GAGAL 1: hari kerja tanpa cabang diterima';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm <> 'Pilih cabang tugas untuk hari Senin.' then raise exception 'TES GAGAL 1: pesan tak terduga: %', sqlerrm; end if;
  end;

  -- 2. hari libur boleh tanpa cabang; hari kerja dengan cabang tersimpan
  perform save_barber_schedule(jsonb_build_object('barber_id', 'SR-A', 'days', jsonb_build_array(
    jsonb_build_object('weekday', 0, 'is_working', false, 'start_time', '10:00', 'end_time', '18:00', 'branch_id', ''),
    jsonb_build_object('weekday', 1, 'is_working', true, 'start_time', '10:00', 'end_time', '18:00', 'branch_id', 'SR-2'))));
  if (select branch_id from barber_schedules where barber_id = 'SR-A' and weekday = 1) is distinct from 'SR-2' then
    raise exception 'TES GAGAL 2: cabang hari Senin tidak tersimpan';
  end if;

  -- 3. hanya satu cabang aktif: boleh kosong
  update branches set is_active = false where id <> 'BRC-001';
  perform save_barber_schedule(jsonb_build_object('barber_id', 'SR-A', 'days', jsonb_build_array(
    jsonb_build_object('weekday', 2, 'is_working', true, 'start_time', '10:00', 'end_time', '18:00', 'branch_id', ''))));
  raise notice 'Tes cabang wajib di jadwal: SEMUA LULUS';
end $test$;
