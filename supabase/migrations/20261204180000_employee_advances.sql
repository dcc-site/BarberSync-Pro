-- Bon (kasbon) karyawan.
-- * employee_advances: uang yang diambil karyawan di muka.
-- * Bon berstatus 'active' otomatis memotong gaji bulan potongnya (deduct_month) di payroll_calc.
-- * Bon yang dikembalikan tunai ditandai 'repaid' sehingga tidak lagi memotong gaji.
-- * Owner & manajer (modul "advances", hanya cabangnya) mencatat bon; barber hanya melihat bon miliknya.

create table if not exists employee_advances (
  id text primary key,
  barber_id text not null references barbers(id) on delete cascade,
  branch_id text references branches(id) on delete set null,
  amount numeric not null check (amount > 0),
  advance_date date not null,
  deduct_month text not null check (deduct_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  notes text not null default '',
  status text not null default 'active' check (status in ('active', 'repaid')),
  repaid_at text not null default '',
  recorded_by uuid,
  created_at text not null default now_wib()
);
create index if not exists idx_adv_barber_month on employee_advances(barber_id, deduct_month);
alter table employee_advances enable row level security;
revoke all on employee_advances from anon, authenticated;
grant all on employee_advances to service_role;

-- Manajer yang sudah punya akses Gaji & Komisi otomatis mendapat akses Bon.
update permissions set allowed_modules = allowed_modules || ',advances'
 where role = 'manager' and (',' || allowed_modules || ',') like '%,commissions,%'
   and (',' || allowed_modules || ',') not like '%,advances,%';
update user_permissions up set allowed_modules = up.allowed_modules || ',advances'
  from profiles p
 where p.id = up.user_id and p.role = 'manager'
   and (',' || up.allowed_modules || ',') like '%,commissions,%'
   and (',' || up.allowed_modules || ',') not like '%,advances,%';

-- Hak kelola bon: Owner, atau manajer dengan modul "advances" (cabangnya saja).
create or replace function advance_can_manage(p_barber text) returns boolean
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_role text; v_branch text;
begin
  select role into v_role from profiles where id = auth.uid() and lower(status) = 'active';
  if v_role = 'owner' then return true; end if;
  if v_role <> 'manager' or not has_module('advances') then return false; end if;
  v_branch := my_branch();
  return v_branch is null or p_barber is null
      or (select branch_id from barbers where id = p_barber) is not distinct from v_branch;
end $$;
revoke all on function advance_can_manage(text) from public, anon, authenticated;

create or replace function list_employee_advances() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_role text; v_my text; v_mgr boolean;
begin
  v_role := app_assert(array['owner','manager','admin','barber']);
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  v_mgr := v_role = 'owner' or (v_role = 'manager' and has_module('advances'));
  if not v_mgr and v_my is null then
    raise exception 'Akses ditolak: hak akses modul "advances" tidak diberikan untuk akun Anda.';
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(a) || jsonb_build_object('barber_name', b.name)
                                    order by a.advance_date desc, a.created_at desc), '[]'::jsonb)
            from employee_advances a join barbers b on b.id = a.barber_id
           where case when v_mgr then advance_can_manage(a.barber_id) or a.barber_id = v_my
                      else a.barber_id = v_my end);
end $$;
revoke all on function list_employee_advances() from public, anon;
grant execute on function list_employee_advances() to authenticated;

create or replace function save_employee_advance(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_b text := nullif(payload->>'barber_id', '');
  v_amt numeric;
  v_date date;
  v_month text;
  v_notes text := left(trim(coalesce(payload->>'notes', '')), 200);
  v_name text; old employee_advances%rowtype;
begin
  perform app_assert(array['owner','manager']);
  begin
    v_amt := nullif(payload->>'amount', '')::numeric;
    v_date := coalesce(nullif(payload->>'advance_date', '')::date, today_wib()::date);
  exception when others then raise exception 'Nominal atau tanggal bon tidak valid.';
  end;
  v_month := coalesce(nullif(payload->>'deduct_month', ''), to_char(v_date, 'YYYY-MM'));
  if v_b is null then raise exception 'Karyawan wajib dipilih.'; end if;
  select name into v_name from barbers where id = v_b;
  if v_name is null then raise exception 'Data karyawan tidak ditemukan.'; end if;
  if v_amt is null or v_amt <= 0 then raise exception 'Nominal bon harus lebih dari 0.'; end if;
  if v_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Bulan potong gaji tidak valid.'; end if;
  if v_month < to_char(v_date, 'YYYY-MM') then raise exception 'Bulan potong gaji tidak boleh sebelum tanggal bon.'; end if;
  if v_date > today_wib()::date then raise exception 'Tanggal bon tidak boleh di masa depan.'; end if;
  if not advance_can_manage(v_b) then
    raise exception 'Akses ditolak: Anda tidak dapat mencatat bon karyawan ini.';
  end if;

  if v_id is null then
    v_id := gen_id('BON');
    insert into employee_advances(id, barber_id, branch_id, amount, advance_date, deduct_month, notes, recorded_by)
    values (v_id, v_b, coalesce(my_branch(), (select branch_id from barbers where id = v_b)),
            v_amt, v_date, v_month, v_notes, auth.uid());
    perform log_activity('ADVANCE_CREATE', 'Mencatat bon ' || v_name || ' sebesar ' || v_amt || ' (potong gaji ' || v_month || ')');
    return jsonb_build_object('success', true, 'id', v_id, 'message', 'Bon ' || v_name || ' berhasil dicatat.');
  end if;

  select * into old from employee_advances where id = v_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;
  if not advance_can_manage(old.barber_id) then raise exception 'Akses ditolak: Anda tidak dapat mengubah bon ini.'; end if;
  update employee_advances set barber_id = v_b, amount = v_amt, advance_date = v_date, deduct_month = v_month, notes = v_notes,
         branch_id = case when v_b = old.barber_id then branch_id else coalesce(my_branch(), (select branch_id from barbers where id = v_b)) end
   where id = v_id;
  perform log_activity('ADVANCE_UPDATE', 'Mengubah bon ' || v_name || ' menjadi ' || v_amt || ' (potong gaji ' || v_month || ')');
  return jsonb_build_object('success', true, 'id', v_id, 'message', 'Bon ' || v_name || ' diperbarui.');
end $$;
revoke all on function save_employee_advance(jsonb) from public, anon;
grant execute on function save_employee_advance(jsonb) to authenticated;

-- Tandai bon sudah dikembalikan tunai (tidak memotong gaji) atau batalkan tanda tersebut.
create or replace function set_employee_advance_repaid(p_id text, p_repaid boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare a employee_advances%rowtype; v_name text;
begin
  perform app_assert(array['owner','manager']);
  select * into a from employee_advances where id = p_id for update;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;
  if not advance_can_manage(a.barber_id) then raise exception 'Akses ditolak: Anda tidak dapat mengubah bon ini.'; end if;
  update employee_advances
     set status = case when p_repaid then 'repaid' else 'active' end,
         repaid_at = case when p_repaid then now_wib() else '' end
   where id = p_id;
  select name into v_name from barbers where id = a.barber_id;
  perform log_activity('ADVANCE_REPAID', (case when p_repaid then 'Menandai lunas tunai' else 'Membatalkan pelunasan' end) ||
                       ' bon ' || coalesce(v_name, '') || ' sebesar ' || a.amount);
  return jsonb_build_object('success', true, 'message',
    case when p_repaid then 'Bon ditandai lunas (dikembalikan tunai) dan tidak memotong gaji.'
         else 'Bon kembali aktif dan akan memotong gaji ' || a.deduct_month || '.' end);
end $$;
revoke all on function set_employee_advance_repaid(text, boolean) from public, anon;
grant execute on function set_employee_advance_repaid(text, boolean) to authenticated;

create or replace function delete_employee_advance(p_id text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare a employee_advances%rowtype;
begin
  perform app_assert(array['owner']);
  select * into a from employee_advances where id = p_id;
  if not found then raise exception 'Data bon tidak ditemukan.'; end if;
  delete from employee_advances where id = p_id;
  perform log_activity('ADVANCE_DELETE', 'Menghapus bon ' || coalesce((select name from barbers where id = a.barber_id), '') ||
                       ' sebesar ' || a.amount);
  return jsonb_build_object('success', true, 'message', 'Catatan bon dihapus.');
end $$;
revoke all on function delete_employee_advance(text) from public, anon;
grant execute on function delete_employee_advance(text) to authenticated;

-- payroll_calc: bon aktif bulan ini memotong gaji (sisa yang boleh dibayarkan berkurang).
do $do$ declare d text;
begin
  select pg_get_functiondef('public.payroll_calc(text,text)'::regprocedure) into d;
  if position('v_adv' in d) > 0 then return; end if;
  if position(E'  v_sdays int := 0; v_sfull int := 0; v_smin int := 0; v_sforgot int := 0;\nbegin' in d) = 0
     or position($a$  v_total := v_base + v_comm + v_prot + v_bonus;
$a$ in d) = 0
     or position($a$    'remaining', greatest(v_total - v_paid - v_unpaid, 0),
    'overpaid', greatest(v_paid + v_unpaid - v_total, 0),$a$ in d) = 0 then
    raise exception 'Anchor payroll_calc';
  end if;
  d := replace(d, E'  v_sdays int := 0; v_sfull int := 0; v_smin int := 0; v_sforgot int := 0;\nbegin',
                  E'  v_sdays int := 0; v_sfull int := 0; v_smin int := 0; v_sforgot int := 0;\n  v_adv numeric := 0; v_adv_cnt int := 0; v_net numeric;\nbegin');
  d := replace(d, $a$  v_total := v_base + v_comm + v_prot + v_bonus;
$a$, $b$  v_total := v_base + v_comm + v_prot + v_bonus;
  select coalesce(sum(amount), 0), count(*) into v_adv, v_adv_cnt
    from employee_advances where barber_id = p_barber and deduct_month = p_month and status = 'active';
  v_net := greatest(v_total - v_adv, 0);
$b$);
  d := replace(d, $a$    'remaining', greatest(v_total - v_paid - v_unpaid, 0),
    'overpaid', greatest(v_paid + v_unpaid - v_total, 0),$a$,
    $b$    'advance', v_adv, 'advance_count', v_adv_cnt, 'net_total', v_net,
    'advance_excess', greatest(v_adv - v_total, 0),
    'remaining', greatest(v_net - v_paid - v_unpaid, 0),
    'overpaid', greatest(v_paid + v_unpaid - v_net, 0),$b$);
  execute d;
end $do$;
