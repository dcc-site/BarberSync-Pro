-- Pengajuan bon oleh karyawan.
-- * Karyawan (punya data staf) mengajukan bon -> status 'pending'.
-- * Owner / manajer cabang (modul "advances") menyetujui -> 'active' (memotong gaji) atau menolak -> 'rejected'.
-- * Karyawan bisa membatalkan pengajuan yang masih menunggu -> 'cancelled'.
-- * Manajer tidak boleh menyetujui pengajuannya sendiri (harus Owner).

alter table employee_advances drop constraint if exists employee_advances_status_check;
alter table employee_advances add constraint employee_advances_status_check
  check (status in ('pending', 'active', 'repaid', 'rejected', 'cancelled'));
alter table employee_advances add column if not exists source text not null default 'admin';
alter table employee_advances add column if not exists requested_amount numeric;
alter table employee_advances add column if not exists reviewed_by uuid;
alter table employee_advances add column if not exists reviewed_at text not null default '';
alter table employee_advances add column if not exists review_note text not null default '';

create or replace function request_employee_advance(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_b text; v_name text; v_amt numeric; v_id text;
  v_today date := today_wib()::date;
  v_month text := coalesce(nullif(payload->>'deduct_month', ''), to_char(today_wib()::date, 'YYYY-MM'));
  v_notes text := left(trim(coalesce(payload->>'notes', '')), 200);
begin
  perform app_assert(array['owner','manager','admin','barber']);
  select id, name into v_b, v_name from barbers where user_id = auth.uid() limit 1;
  if v_b is null then raise exception 'Akun Anda belum terhubung ke data karyawan. Hubungi Owner.'; end if;
  begin
    v_amt := nullif(payload->>'amount', '')::numeric;
  exception when others then raise exception 'Nominal bon tidak valid.';
  end;
  if v_amt is null or v_amt <= 0 then raise exception 'Nominal bon harus lebih dari 0.'; end if;
  if v_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or v_month < to_char(v_today, 'YYYY-MM') then
    raise exception 'Bulan potong gaji tidak valid.';
  end if;
  if v_month > to_char(v_today + interval '3 months', 'YYYY-MM') then
    raise exception 'Bulan potong gaji maksimal 3 bulan ke depan.';
  end if;
  if v_notes = '' then raise exception 'Alasan pengajuan bon wajib diisi.'; end if;
  if (select count(*) from employee_advances where barber_id = v_b and status = 'pending') >= 3 then
    raise exception 'Anda masih punya 3 pengajuan bon yang menunggu persetujuan.';
  end if;

  v_id := gen_id('BON');
  insert into employee_advances(id, barber_id, branch_id, amount, requested_amount, advance_date, deduct_month, notes,
                                status, source, recorded_by)
  values (v_id, v_b, barber_branch_on(v_b, v_today), v_amt, v_amt, v_today, v_month, v_notes,
          'pending', 'request', auth.uid());
  perform log_activity('ADVANCE_REQUEST', v_name || ' mengajukan bon sebesar ' || v_amt || ' (potong gaji ' || v_month || ')');
  return jsonb_build_object('success', true, 'id', v_id,
    'message', 'Pengajuan bon terkirim. Tunggu persetujuan Owner/Manajer.');
end $$;
revoke all on function request_employee_advance(jsonb) from public, anon;
grant execute on function request_employee_advance(jsonb) to authenticated;

create or replace function cancel_employee_advance_request(p_id text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare a employee_advances%rowtype;
begin
  perform app_assert(array['owner','manager','admin','barber']);
  select * into a from employee_advances where id = p_id for update;
  if not found or a.barber_id is distinct from (select id from barbers where user_id = auth.uid() limit 1) then
    raise exception 'Pengajuan bon tidak ditemukan.';
  end if;
  if a.status <> 'pending' then raise exception 'Pengajuan ini sudah diproses dan tidak dapat dibatalkan.'; end if;
  update employee_advances set status = 'cancelled', reviewed_at = now_wib() where id = p_id;
  perform log_activity('ADVANCE_CANCEL', 'Membatalkan pengajuan bon sebesar ' || a.amount);
  return jsonb_build_object('success', true, 'message', 'Pengajuan bon dibatalkan.');
end $$;
revoke all on function cancel_employee_advance_request(text) from public, anon;
grant execute on function cancel_employee_advance_request(text) to authenticated;

-- payload: id, approve (bool), amount (opsional, saat menyetujui), deduct_month (opsional), note (alasan / catatan)
create or replace function review_employee_advance(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a employee_advances%rowtype; v_role text; v_name text;
  v_ok boolean := coalesce(payload->>'approve', 'false') = 'true';
  v_note text := left(trim(coalesce(payload->>'note', '')), 200);
  v_amt numeric; v_month text;
begin
  v_role := app_assert(array['owner','manager']);
  select * into a from employee_advances where id = payload->>'id' for update;
  if not found then raise exception 'Pengajuan bon tidak ditemukan.'; end if;
  if a.status <> 'pending' then raise exception 'Pengajuan ini sudah diproses.'; end if;
  if not advance_can_manage(a.barber_id) then raise exception 'Akses ditolak: Anda tidak dapat memproses pengajuan ini.'; end if;
  if v_role <> 'owner' and a.barber_id = (select id from barbers where user_id = auth.uid() limit 1) then
    raise exception 'Pengajuan bon Anda sendiri harus disetujui Owner.';
  end if;
  select name into v_name from barbers where id = a.barber_id;

  if not v_ok then
    if v_note = '' then raise exception 'Alasan penolakan wajib diisi.'; end if;
    update employee_advances set status = 'rejected', reviewed_by = auth.uid(), reviewed_at = now_wib(), review_note = v_note
     where id = a.id;
    perform log_activity('ADVANCE_REJECT', 'Menolak pengajuan bon ' || coalesce(v_name, '') || ' sebesar ' || a.amount);
    return jsonb_build_object('success', true, 'message', 'Pengajuan bon ' || coalesce(v_name, '') || ' ditolak.');
  end if;

  begin
    v_amt := coalesce(nullif(payload->>'amount', '')::numeric, a.amount);
  exception when others then raise exception 'Nominal bon tidak valid.';
  end;
  v_month := coalesce(nullif(payload->>'deduct_month', ''), a.deduct_month);
  if v_amt <= 0 then raise exception 'Nominal bon harus lebih dari 0.'; end if;
  if v_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or v_month < to_char(a.advance_date, 'YYYY-MM') then
    raise exception 'Bulan potong gaji tidak valid.';
  end if;
  update employee_advances
     set status = 'active', amount = v_amt, deduct_month = v_month,
         reviewed_by = auth.uid(), reviewed_at = now_wib(), review_note = v_note
   where id = a.id;
  perform log_activity('ADVANCE_APPROVE', 'Menyetujui bon ' || coalesce(v_name, '') || ' sebesar ' || v_amt || ' (potong gaji ' || v_month || ')');
  return jsonb_build_object('success', true, 'message',
    'Bon ' || coalesce(v_name, '') || ' disetujui dan akan memotong gaji ' || v_month || '.');
end $$;
revoke all on function review_employee_advance(jsonb) from public, anon;
grant execute on function review_employee_advance(jsonb) to authenticated;

-- Ubah bon & tandai lunas hanya untuk bon yang sudah disetujui/aktif.
do $do$ declare d text;
begin
  select pg_get_functiondef('public.save_employee_advance(jsonb)'::regprocedure) into d;
  if position('old.status' in d) = 0 then
    if position($a$  select * into old from employee_advances where id = v_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;$a$ in d) = 0 then
      raise exception 'Anchor save_employee_advance';
    end if;
    d := replace(d, $a$  select * into old from employee_advances where id = v_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;$a$,
      $b$  select * into old from employee_advances where id = v_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;
  if old.status <> 'active' then raise exception 'Hanya bon yang aktif yang dapat diubah.'; end if;$b$);
    execute d;
  end if;

  select pg_get_functiondef('public.set_employee_advance_repaid(text,boolean)'::regprocedure) into d;
  if position('a.status not in' in d) = 0 then
    if position($a$  select * into a from employee_advances where id = p_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;$a$ in d) = 0 then
      raise exception 'Anchor set_employee_advance_repaid';
    end if;
    d := replace(d, $a$  select * into a from employee_advances where id = p_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;$a$,
      $b$  select * into a from employee_advances where id = p_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;
  if a.status not in ('active', 'repaid') then raise exception 'Bon ini belum disetujui.'; end if;$b$);
    execute d;
  end if;
end $do$;
