-- Gaji harian (uang harian absensi) berbeda per staf.
-- * barbers.daily_allowance: nominal per hari masuk untuk staf itu. Kosong = ikut nominal toko
--   (att_daily_allowance); 0 = staf ini tidak mendapat uang harian.
-- * Ikut riwayat gaji per bulan (barber_pay_rates), jadi mengubahnya tidak mengubah bulan lama.
-- * Syarat mendapat uang harian tidak berubah (attendance_days). Selama tidak diisi, hitungan sama persis.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

alter table barbers add column daily_allowance numeric check (daily_allowance between 0 and 10000000);
alter table barber_pay_rates add column daily_allowance numeric;

-- ---------- riwayat per bulan ----------
select pg_temp.tambal('public.barber_pay_history()',
  $a$bonus_type, updated_by)
    values (old.tenant_id, old.id, '0000-00', old.base_salary, old.salary_protection, old.bonus_target, old.bonus_amount, old.bonus_type, auth.uid());$a$,
  $b$bonus_type, daily_allowance, updated_by)
    values (old.tenant_id, old.id, '0000-00', old.base_salary, old.salary_protection, old.bonus_target, old.bonus_amount, old.bonus_type, old.daily_allowance, auth.uid());$b$);
select pg_temp.tambal('public.barber_pay_history()',
  $a$bonus_type, updated_by)
  values (new.tenant_id, new.id, v_m, new.base_salary, new.salary_protection, new.bonus_target, new.bonus_amount, new.bonus_type, auth.uid());$a$,
  $b$bonus_type, daily_allowance, updated_by)
  values (new.tenant_id, new.id, v_m, new.base_salary, new.salary_protection, new.bonus_target, new.bonus_amount, new.bonus_type, new.daily_allowance, auth.uid());$b$);
drop trigger barber_pay_history on barbers;
create trigger barber_pay_history after update on barbers for each row
  when ((old.base_salary, old.salary_protection, old.bonus_target, old.bonus_amount, old.bonus_type, old.daily_allowance)
        is distinct from (new.base_salary, new.salary_protection, new.bonus_target, new.bonus_amount, new.bonus_type, new.daily_allowance))
  execute function barber_pay_history();

-- Nominal yang berlaku untuk satu staf di satu bulan
create function barber_daily_allowance(p_barber text, p_month text) returns numeric
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $f$
declare v numeric;
begin
  select daily_allowance into v from barber_pay_rates
   where barber_id = p_barber and period_month <= p_month order by period_month desc limit 1;
  if not found then select daily_allowance into v from barbers where id = p_barber; end if;
  return coalesce(v, (attendance_settings()->>'daily_allowance')::numeric);
end $f$;
alter function barber_daily_allowance(text, text) owner to barbersync_app;
revoke all on function barber_daily_allowance(text, text) from public, anon, authenticated;

-- ---------- absensi ----------
select pg_temp.tambal('public.attendance_days(text,text)',
  $a$v_amt numeric := (cfg->>'daily_allowance')::numeric;$a$, $b$v_amt numeric := barber_daily_allowance(p_barber, p_month);$b$);
select pg_temp.tambal('public.attendance_month(text,text)',
  $a$'staff_role', b.staff_role,$a$, $b$'staff_role', b.staff_role, 'daily_allowance', barber_daily_allowance(b.id, p_month),$b$);

-- ---------- data staf ----------
-- Aplikasi versi lama tidak mengirim daily_allowance: nilai yang tersimpan dipertahankan.
select pg_temp.tambal('public.save_barber(jsonb)', $a$v_old barbers%rowtype;
begin$a$, $b$v_old barbers%rowtype;
  v_daily numeric := nullif(payload->>'daily_allowance', '')::numeric;
begin$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$  if v_ctype = 'percent' and v_comm > 100 then$a$,
  $b$  if v_daily < 0 or v_daily > 10000000 then raise exception 'Gaji harian harus antara 0 dan Rp10.000.000.'; end if;
  if v_ctype = 'percent' and v_comm > 100 then$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$    if not found then raise exception 'Data Staff tidak ditemukan.'; end if;
    perform assert_branch_role_covers$a$, $b$    if not found then raise exception 'Data Staff tidak ditemukan.'; end if;
    if not payload ? 'daily_allowance' then v_daily := v_old.daily_allowance; end if;
    perform assert_branch_role_covers$b$);
select pg_temp.tambal('public.save_barber(jsonb)',
  $a$v_old.bonus_target, v_old.bonus_amount, v_old.bonus_type) is distinct from (v_base, v_prot, v_ctype, v_comm, v_target, v_bonus, v_btype) then$a$,
  $b$v_old.bonus_target, v_old.bonus_amount, v_old.bonus_type, v_old.daily_allowance) is distinct from (v_base, v_prot, v_ctype, v_comm, v_target, v_bonus, v_btype, v_daily) then$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$v_old.bonus_type)
         is distinct from (v_base, v_prot, v_ctype, v_comm, v_target, v_bonus, v_btype) then$a$,
  $b$v_old.bonus_type, v_old.daily_allowance)
         is distinct from (v_base, v_prot, v_ctype, v_comm, v_target, v_bonus, v_btype, v_daily) then$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$v_old.bonus_amount || ' -> ' || v_bonus);$a$,
  $b$v_old.bonus_amount || ' -> ' || v_bonus ||
        ', harian ' || coalesce(v_old.daily_allowance::text, 'ikut toko') || ' -> ' || coalesce(v_daily::text, 'ikut toko'));$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$staff_role = v_staff, branch_id = v_branch,$a$,
  $b$staff_role = v_staff, branch_id = v_branch, daily_allowance = v_daily,$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$staff_role, branch_id, start_month)$a$, $b$staff_role, branch_id, start_month, daily_allowance)$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$coalesce(v_start, left(today_wib(), 7)));$a$, $b$coalesce(v_start, left(today_wib(), 7)), v_daily);$b$);

-- staf lain tidak melihat gaji harian rekan kerjanya
select pg_temp.tambal('public.get_all_app_data()', $a$'commission_value','start_month']$a$, $b$'commission_value','start_month','daily_allowance']$b$);
