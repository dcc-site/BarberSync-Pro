-- Perbaikan gaji & komisi (hasil audit):
-- * Pembayaran gaji dikunci per staf (tidak bisa tercatat dua kali) dan wajib terhubung ke bulan gaji.
-- * Manajer: tidak bisa mencatat/menandai/mengubah gaji sendiri, dan hanya untuk cabangnya.
-- * Gaji pokok, proteksi, dan bonus punya riwayat per bulan (barber_pay_rates): perubahan tidak mengubah bulan lama.
-- * Bulan mulai kerja (barbers.start_month): sebelum itu tidak ada gaji tetap. Kosong = ditebak dari aktivitas pertama.
-- * Bon dipotong dari gabungan semua cabang; sisa bon yang melebihi gaji pindah ke bulan berikutnya
--   (mulai bon bulan 2026-12, supaya bulan-bulan lama yang sudah dibereskan manual tidak ikut berubah).
-- * Jumlah layanan memakai qty. Catatan gaji/bon tidak lagi dikirim ke akun kasir.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

alter table barbers add column start_month text check (start_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$');

-- '0000-00' = nilai awal sebelum perubahan pertama
create table barber_pay_rates (
  tenant_id text not null default app_tenant_id() references tenants(id),
  barber_id text not null,
  period_month text not null check (period_month ~ '^([0-9]{4}-(0[1-9]|1[0-2])|0000-00)$'),
  base_salary numeric not null default 0,
  salary_protection numeric not null default 0,
  bonus_target numeric not null default 0,
  bonus_amount numeric not null default 0,
  bonus_type text not null default 'fixed',
  updated_by uuid,
  updated_at text not null default now_wib(),
  primary key (barber_id, period_month),
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade
);
alter table barber_pay_rates enable row level security;
create policy tenant_isolation on barber_pay_rates for all to barbersync_app
  using (tenant_id = (select app_tenant_id())) with check (tenant_id = (select app_tenant_id()));
revoke all on barber_pay_rates from public, anon, authenticated;
grant select, insert, update, delete on barber_pay_rates to barbersync_app, service_role;

create function barber_pay_history() returns trigger
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare v_m text := coalesce(nullif(current_setting('app.pay_month', true), ''), left(today_wib(), 7));
begin
  if not exists (select 1 from barber_pay_rates where barber_id = old.id) then
    insert into barber_pay_rates(tenant_id, barber_id, period_month, base_salary, salary_protection, bonus_target, bonus_amount, bonus_type, updated_by)
    values (old.tenant_id, old.id, '0000-00', old.base_salary, old.salary_protection, old.bonus_target, old.bonus_amount, old.bonus_type, auth.uid());
  end if;
  delete from barber_pay_rates where barber_id = old.id and period_month >= v_m;
  insert into barber_pay_rates(tenant_id, barber_id, period_month, base_salary, salary_protection, bonus_target, bonus_amount, bonus_type, updated_by)
  values (new.tenant_id, new.id, v_m, new.base_salary, new.salary_protection, new.bonus_target, new.bonus_amount, new.bonus_type, auth.uid());
  return null;
end $f$;
alter function barber_pay_history() owner to barbersync_app;
revoke all on function barber_pay_history() from public, anon, authenticated;
create trigger barber_pay_history after update on barbers for each row
  when ((old.base_salary, old.salary_protection, old.bonus_target, old.bonus_amount, old.bonus_type)
        is distinct from (new.base_salary, new.salary_protection, new.bonus_target, new.bonus_amount, new.bonus_type))
  execute function barber_pay_history();

create function barber_start_month(p_barber text) returns text
language sql stable security definer set search_path to 'public', 'pg_temp' as $f$
  select coalesce(b.start_month, least(
      (select to_char(min(sh.shift_date), 'YYYY-MM') from barber_shifts sh where sh.barber_id = b.id),
      (select left(min(t.created_at), 7) from transaction_items i join transactions t on t.id = i.transaction_id where i.barber_id = b.id),
      (select left(min(t.created_at), 7) from transactions t where t.cashier_id = b.user_id),
      (select min(cp.period_month) from commission_payouts cp where cp.barber_id = b.id),
      left(today_wib(), 7)))
    from barbers b where b.id = p_barber
$f$;
alter function barber_start_month(text) owner to barbersync_app;
revoke all on function barber_start_month(text) from public, anon, authenticated;

-- ---------- perhitungan ----------
select pg_temp.tambal('public.payroll_calc(text,text)', $a$v_prod numeric := 0;
begin$a$, $b$v_prod numeric := 0;
  v_carry numeric := 0; pr barber_pay_rates%rowtype; v_start text;
begin$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$  if not found then raise exception 'Data staf tidak ditemukan.'; end if;$a$,
$b$  if not found then raise exception 'Data staf tidak ditemukan.'; end if;
  -- pengaturan gaji yang berlaku di bulan itu
  select * into pr from barber_pay_rates where barber_id = p_barber and period_month <= p_month order by period_month desc limit 1;
  if found then
    b.base_salary := pr.base_salary; b.salary_protection := pr.salary_protection;
    b.bonus_target := pr.bonus_target; b.bonus_amount := pr.bonus_amount; b.bonus_type := pr.bonus_type;
  end if;
  v_start := barber_start_month(p_barber);
  if p_month < v_start then b.base_salary := 0; b.salary_protection := 0; b.bonus_amount := 0; end if;$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$coalesce(sum(i.commission_amount), 0), count(*)
    into v_rev$a$, $b$coalesce(sum(i.commission_amount), 0), coalesce(sum(i.qty), 0)
    into v_rev$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$  v_net := greatest(v_total - v_adv, 0);$a$,
$b$  -- sisa bon bulan sebelumnya yang belum tertutup gaji
  if p_month > '2026-12' and exists (select 1 from employee_advances where barber_id = p_barber and status = 'active'
                                      and deduct_month >= '2026-12' and deduct_month < p_month) then
    v_carry := (payroll_calc(p_barber, to_char(to_date(p_month, 'YYYY-MM') - 1, 'YYYY-MM'))->>'advance_excess')::numeric;
    v_adv := v_adv + v_carry;
  end if;
  v_net := greatest(v_total - v_adv, 0);$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$'advance_count', v_adv_cnt,$a$,
  $b$'advance_count', v_adv_cnt, 'advance_carry', v_carry, 'start_month', v_start,$b$);

select pg_temp.tambal('public.payroll_split(text,text)', $a$  v_att boolean :=$a$,
$b$  v_exc numeric; v_left numeric; v_take numeric; v_pool numeric; i int; n int; x jsonb;
  v_att boolean :=$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$coalesce(sum(i.commission_amount), 0), count(*)
      into v_rev$a$, $b$coalesce(sum(i.commission_amount), 0), coalesce(sum(i.qty), 0)
      into v_rev$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$    v_net := greatest(v_total - v_adv, 0);$a$,
$b$    if br = v_primary then v_adv := v_adv + (g->>'advance_carry')::numeric; end if;
    v_net := greatest(v_total - v_adv, 0);$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$'advance_count', v_adv_cnt,$a$,
  $b$'advance_count', v_adv_cnt, 'advance_carry', case when br = v_primary then (g->>'advance_carry')::numeric else 0 end,$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$  end loop;
  return res;$a$, $b$  end loop;

  -- bon yang melebihi gaji satu cabang dipotong dari cabang lain: dari sisa yang belum dibayar dulu, lalu dari gaji bersihnya
  n := jsonb_array_length(res);
  select coalesce(sum((value->>'advance_excess')::numeric), 0) into v_exc from jsonb_array_elements(res);
  v_left := v_exc;
  for i in 0 .. 2 * n - 1 loop
    exit when v_left <= 0;
    x := res->(i % n);
    v_take := least(v_left, (x->>(case when i < n then 'remaining' else 'net_total' end))::numeric);
    if v_take > 0 then
      v_net := (x->>'net_total')::numeric - v_take;
      res := jsonb_set(res, array[(i % n)::text], x || jsonb_build_object(
        'advance', (x->>'advance')::numeric + v_take, 'advance_shared', coalesce((x->>'advance_shared')::numeric, 0) + v_take, 'net_total', v_net,
        'remaining', greatest(v_net - (x->>'paid')::numeric - (x->>'recorded_unpaid')::numeric, 0),
        'overpaid', greatest((x->>'paid')::numeric + (x->>'recorded_unpaid')::numeric - v_net, 0)));
      v_left := v_left - v_take;
    end if;
  end loop;
  v_exc := v_exc - v_left;  -- yang berhasil dipindah: kurangi dari cabang asalnya
  for i in 0 .. n - 1 loop
    exit when v_exc <= 0;
    x := res->i;
    v_take := least(v_exc, (x->>'advance_excess')::numeric);
    if v_take > 0 then
      res := jsonb_set(res, array[i::text], x || jsonb_build_object('advance', (x->>'advance')::numeric - v_take,
        'advance_excess', (x->>'advance_excess')::numeric - v_take));
      v_exc := v_exc - v_take;
    end if;
  end loop;

  -- jumlah sisa semua cabang tidak pernah melebihi sisa gabungan (cabang lain bisa sudah lebih bayar)
  v_pool := (g->>'remaining')::numeric;
  for i in 0 .. n - 1 loop
    x := res->i;
    v_take := least((x->>'remaining')::numeric, v_pool);
    if v_take < (x->>'remaining')::numeric then
      res := jsonb_set(res, array[i::text], x || jsonb_build_object('remaining', v_take, 'paid_elsewhere', (x->>'remaining')::numeric - v_take));
    end if;
    v_pool := v_pool - v_take;
  end loop;
  return res;$b$);

-- bulan sebelum staf mulai bekerja tidak ditampilkan, kecuali memang ada isinya
select pg_temp.tambal('public.payroll_rows(text)', $a$    for x in select value from jsonb_array_elements(payroll_split(r.id, p_month)) loop$a$,
$b$    for x in select value from jsonb_array_elements(payroll_split(r.id, p_month)) loop
      if p_month < x->>'start_month' and (x->>'total')::numeric + (x->>'advance')::numeric + (x->>'paid')::numeric + (x->>'recorded_unpaid')::numeric = 0 then continue; end if;$b$);

-- ---------- pembayaran ----------
select pg_temp.tambal('public.create_commission_payout(jsonb)', $a$  if coalesce(payload->>'barber_id', '') = '' then raise exception 'Staf wajib dipilih.'; end if;$a$,
$b$  if coalesce(payload->>'barber_id', '') = '' then raise exception 'Staf wajib dipilih.'; end if;
  if v_month is null then raise exception 'Bulan gaji wajib diisi.'; end if;
  if not exists (select 1 from barbers where id = payload->>'barber_id') then raise exception 'Data staf tidak ditemukan.'; end if;
  perform payout_guard(payload->>'barber_id');
  -- satu pembayaran per staf dalam satu waktu, supaya sisa gaji selalu dihitung setelah pembayaran sebelumnya tersimpan
  perform pg_advisory_xact_lock(hashtext('bs_payout:' || (payload->>'barber_id')));$b$);

create function payout_guard(p_barber text) returns void
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
begin
  if (select role from profiles where id = auth.uid()) <> 'owner'
     and exists (select 1 from barbers where id = p_barber and user_id = auth.uid()) then
    raise exception 'Gaji Anda sendiri hanya dapat dicatat oleh Owner.';
  end if;
end $f$;
alter function payout_guard(text) owner to barbersync_app;
revoke all on function payout_guard(text) from public, anon, authenticated;

create or replace function mark_payout_paid(p_id text) returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare p commission_payouts%rowtype;
begin
  perform app_assert(array['owner','manager']);
  perform require_module('commissions');
  select * into p from commission_payouts where id = p_id for update;
  if not found then raise exception 'Data pencairan komisi tidak ditemukan.'; end if;
  if my_branch() is not null and coalesce(p.branch_id, (select branch_id from barbers where id = p.barber_id)) is distinct from my_branch() then
    raise exception 'Anda hanya dapat mencatat gaji staf di cabang Anda.';
  end if;
  perform payout_guard(p.barber_id);
  if p.status = 'paid' then raise exception 'Pembayaran ini sudah ditandai dibayar.'; end if;
  update commission_payouts set status = 'paid', paid_at = now_wib() where id = p_id;
  perform log_activity('PAYROLL_PAID', 'Menandai dibayar gaji ' || coalesce(p.period_month, p.period_label) || ' untuk ' ||
                       coalesce((select name from barbers where id = p.barber_id), '') || ' sebesar ' || p.total_paid);
  return jsonb_build_object('success', true, 'message', 'Pembayaran ditandai sudah dibayar.');
end $f$;

-- ---------- data staf ----------
select pg_temp.tambal('public.save_barber(jsonb)', $a$'manager','barber') then payload->>'staff_role' else 'barber' end;
begin$a$, $b$'manager','barber') then payload->>'staff_role' else 'barber' end;
  v_start text := nullif(payload->>'start_month', ''); v_pay text := nullif(payload->>'pay_month', ''); v_old barbers%rowtype;
begin$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$  if v_id is not null then
    update barbers$a$, $b$  if v_start is not null and v_start !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Bulan mulai kerja tidak valid.'; end if;
  if v_pay is not null and (v_pay !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or v_pay > left(today_wib(), 7)) then
    raise exception 'Bulan berlaku gaji tidak valid.';
  end if;
  if v_id is not null then
    select * into v_old from barbers where id = v_id for update;
    if not found then raise exception 'Data Staff tidak ditemukan.'; end if;
    if (select role from profiles where id = auth.uid()) <> 'owner' then
      if v_old.user_id = auth.uid() and (v_old.base_salary, v_old.salary_protection, v_old.commission_type, v_old.commission_value,
           v_old.bonus_target, v_old.bonus_amount, v_old.bonus_type) is distinct from (v_base, v_prot, v_ctype, v_comm, v_target, v_bonus, v_btype) then
        raise exception 'Gaji, komisi, dan bonus Anda sendiri hanya dapat diubah oleh Owner.';
      end if;
      v_pay := null; v_start := v_old.start_month;  -- bulan lama hanya boleh diubah Owner
    end if;
    perform set_config('app.pay_month', coalesce(v_pay, ''), true);
    if (v_old.base_salary, v_old.salary_protection, v_old.commission_type, v_old.commission_value, v_old.bonus_target, v_old.bonus_amount, v_old.bonus_type)
         is distinct from (v_base, v_prot, v_ctype, v_comm, v_target, v_bonus, v_btype) then
      perform log_activity('BARBER_PAY', 'Mengubah gaji ' || v_name || ' mulai ' || coalesce(v_pay, left(today_wib(), 7)) || ': pokok ' || v_old.base_salary || ' -> ' || v_base ||
        ', proteksi ' || v_old.salary_protection || ' -> ' || v_prot || ', komisi ' || v_old.commission_value || ' -> ' || v_comm || ', bonus ' || v_old.bonus_amount || ' -> ' || v_bonus);
    end if;
    update barbers$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$staff_role = v_staff, branch_id = v_branch
     where id = v_id;$a$, $b$staff_role = v_staff, branch_id = v_branch,
           start_month = case when payload ? 'start_month' then v_start else start_month end
     where id = v_id;
    perform set_config('app.pay_month', '', true);$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$salary_protection, staff_role, branch_id)$a$, $b$salary_protection, staff_role, branch_id, start_month)$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$v_prot, v_staff, v_branch);$a$, $b$v_prot, v_staff, v_branch, coalesce(v_start, left(today_wib(), 7)));$b$);

-- ---------- data yang dikirim ke aplikasi ----------
select pg_temp.tambal('public.get_all_app_data()', $a$and (v_role <> 'barber' or cp.barber_id = v_my_barber)),$a$,
  $b$and (v_role = 'owner' or (v_role = 'manager' and has_module('commissions')) or cp.barber_id = v_my_barber)),$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$from (select * from activity_logs order by$a$,
  $b$from (select * from activity_logs where v_priv or action !~ '^(PAYROLL_|ADVANCE_|DELETE_PAYOUT|BARBER_PAY)' order by$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$'bonus_type','commission_type','commission_value']$a$,
  $b$'bonus_type','commission_type','commission_value','start_month']$b$);
