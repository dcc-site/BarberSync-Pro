alter table commission_payouts add column if not exists period_month text;
alter table commission_payouts add column if not exists base_salary numeric not null default 0;
alter table commission_payouts add column if not exists protection_amount numeric not null default 0;
alter table commission_payouts add column if not exists notes text not null default '';
alter table commission_payouts add column if not exists created_at text not null default now_wib();
create index if not exists idx_payout_barber_month on commission_payouts(barber_id, period_month);

create or replace function payroll_calc(p_barber text, p_month text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  b barbers%rowtype;
  v_rev numeric := 0; v_comm numeric := 0; v_cnt int := 0;
  v_prot numeric := 0; v_bonus numeric := 0; v_base numeric := 0; v_total numeric;
  v_paid numeric := 0; v_unpaid numeric := 0;
  v_pbase numeric := 0; v_pcomm numeric := 0; v_pbonus numeric := 0;
begin
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Periode bulan tidak valid.'; end if;
  select * into b from barbers where id = p_barber;
  if not found then raise exception 'Data staf tidak ditemukan.'; end if;

  select coalesce(sum(i.subtotal), 0), coalesce(sum(i.commission_amount), 0), count(*)
    into v_rev, v_comm, v_cnt
    from transaction_items i join transactions t on t.id = i.transaction_id
   where i.barber_id = p_barber and i.item_type = 'service'
     and t.status = 'paid' and left(t.created_at, 7) = p_month;

  if coalesce(b.salary_protection, 0) > 0 and v_comm < b.salary_protection then
    v_prot := b.salary_protection - v_comm;
  end if;
  if coalesce(b.bonus_amount, 0) > 0 and (coalesce(b.bonus_target, 0) = 0 or v_rev >= b.bonus_target) then
    v_bonus := case when b.bonus_type = 'percent' then round(v_rev * b.bonus_amount / 100) else b.bonus_amount end;
  end if;
  v_base := coalesce(b.base_salary, 0);
  v_total := v_base + v_comm + v_prot + v_bonus;

  select coalesce(sum(total_paid) filter (where status = 'paid'), 0),
         coalesce(sum(total_paid) filter (where status <> 'paid'), 0),
         coalesce(sum(base_salary), 0), coalesce(sum(total_commission), 0), coalesce(sum(bonus_amount), 0)
    into v_paid, v_unpaid, v_pbase, v_pcomm, v_pbonus
    from commission_payouts where barber_id = p_barber and period_month = p_month;

  return jsonb_build_object(
    'barber_id', b.id, 'name', b.name, 'staff_role', b.staff_role, 'branch_id', b.branch_id,
    'month', p_month, 'service_count', v_cnt, 'service_revenue', v_rev,
    'base_salary', v_base, 'commission', v_comm, 'protection', v_prot,
    'salary_protection', coalesce(b.salary_protection, 0),
    'bonus', v_bonus, 'bonus_target', coalesce(b.bonus_target, 0),
    'bonus_amount_setting', coalesce(b.bonus_amount, 0), 'bonus_type', b.bonus_type,
    'commission_type', b.commission_type, 'commission_value', b.commission_value,
    'total', v_total, 'paid', v_paid, 'recorded_unpaid', v_unpaid,
    'remaining', greatest(v_total - v_paid - v_unpaid, 0),
    'remaining_base', greatest(v_base - v_pbase, 0),
    'remaining_commission', greatest(v_comm + v_prot - v_pcomm, 0),
    'remaining_bonus', greatest(v_bonus - v_pbonus, 0));
end $$;
revoke all on function payroll_calc(text, text) from public, anon, authenticated;

create or replace function payroll_rows(p_month text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; v_branch text; v_my text; res jsonb := '[]'::jsonb; r record;
begin
  v_role := app_assert(array['owner','manager','admin','barber']);
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  if v_role <> 'owner' and not has_module('commissions') then
    if v_my is null then raise exception 'Akses ditolak: hak akses modul "commissions" tidak diberikan untuk akun Anda.'; end if;
  end if;
  v_branch := my_branch();
  for r in
    select b.id from barbers b
     where case
             when v_role = 'owner' then true
             when v_role = 'manager' and has_module('commissions') then (v_branch is null or b.branch_id = v_branch)
             else b.id = v_my
           end
     order by b.name
  loop
    res := res || jsonb_build_array(payroll_calc(r.id, p_month));
  end loop;
  return res;
end $$;
revoke all on function payroll_rows(text) from public, anon;
grant execute on function payroll_rows(text) to authenticated;

create or replace function create_commission_payout(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_comm numeric := coalesce(nullif(payload->>'total_commission', '')::numeric, 0);
  v_bonus numeric := coalesce(nullif(payload->>'bonus_amount', '')::numeric, 0);
  v_base numeric := coalesce(nullif(payload->>'base_salary', '')::numeric, 0);
  v_status text := case when payload->>'status' = 'unpaid' then 'unpaid' else 'paid' end;
  v_month text := nullif(payload->>'period_month', '');
  v_label text := trim(coalesce(payload->>'period_label', ''));
  v_branch text; v_calc jsonb; v_total numeric; v_prot numeric := 0;
begin
  perform app_assert(array['owner','manager']);
  perform require_module('commissions');
  if coalesce(payload->>'barber_id', '') = '' then raise exception 'Staf wajib dipilih.'; end if;
  if v_comm < 0 or v_bonus < 0 or v_base < 0 then raise exception 'Nominal tidak boleh negatif.'; end if;
  v_total := v_base + v_comm + v_bonus;
  if v_total <= 0 then raise exception 'Total pencairan harus lebih dari 0.'; end if;

  if v_month is not null then
    v_calc := payroll_calc(payload->>'barber_id', v_month);
    if my_branch() is not null and (v_calc->>'branch_id') is distinct from my_branch() then
      raise exception 'Anda hanya dapat mencatat gaji staf di cabang Anda.';
    end if;
    if v_total > (v_calc->>'remaining')::numeric + 0.5 then
      raise exception 'Pencairan melebihi sisa hak bulan %. Sisa yang belum dicatat: Rp %.', v_month,
        replace(to_char((v_calc->>'remaining')::numeric, 'FM999,999,999,990'), ',', '.');
    end if;
    v_prot := least(v_comm, (v_calc->>'protection')::numeric);
    if v_label = '' then v_label := 'Gaji ' || v_month; end if;
  elsif v_label = '' then
    raise exception 'Periode pencairan wajib diisi.';
  end if;

  v_branch := coalesce(my_branch(), nullif(payload->>'branch_id', ''), (select branch_id from barbers where id = payload->>'barber_id'));
  insert into commission_payouts(id, barber_id, period_label, period_month, base_salary, total_commission, protection_amount,
                                 bonus_amount, total_paid, status, paid_at, recorded_by, branch_id, notes, created_at)
  values (gen_id('PAY'), payload->>'barber_id', v_label, v_month, v_base, v_comm, v_prot,
          v_bonus, v_total, v_status, case when v_status = 'paid' then now_wib() else '' end, auth.uid(), v_branch,
          left(trim(coalesce(payload->>'notes', '')), 200), now_wib());
  perform log_activity('PAYROLL_PAYOUT', 'Mencatat pencairan gaji ' || coalesce(v_month, v_label) || ' untuk ' ||
                       coalesce((select name from barbers where id = payload->>'barber_id'), '') || ' sebesar ' || v_total);
  return jsonb_build_object('success', true, 'message', 'Pencairan gaji berhasil dicatat.');
end $$;
revoke all on function create_commission_payout(jsonb) from public, anon;
grant execute on function create_commission_payout(jsonb) to authenticated;

create or replace function delete_commission_payout(p_id text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare p commission_payouts%rowtype;
begin
  perform app_assert(array['owner']);
  select * into p from commission_payouts where id = p_id;
  if not found then raise exception 'Data pencairan tidak ditemukan.'; end if;
  delete from commission_payouts where id = p_id;
  perform log_activity('DELETE_PAYOUT', 'Menghapus catatan pencairan ' || coalesce(p.period_month, p.period_label) || ' sebesar ' || p.total_paid);
  return jsonb_build_object('success', true, 'message', 'Catatan pencairan dihapus.');
end $$;
revoke all on function delete_commission_payout(text) from public, anon;
grant execute on function delete_commission_payout(text) to authenticated;
