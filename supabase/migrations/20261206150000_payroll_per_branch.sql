-- =========================================================================
-- Gaji per cabang: staf yang bertugas di beberapa cabang mendapat gaji terpisah
-- untuk tiap cabang (tidak digabung).
-- - Komisi & omzet: dari transaksi di cabang itu.
-- - Gaji pokok: dibagi sesuai jumlah hari shift di tiap cabang (bila belum ada shift,
--   penuh di cabang utama).
-- - Proteksi gaji & bonus: dihitung dari total gabungan (payroll_calc), lalu dibagi
--   sesuai porsi omzet tiap cabang (bila omzet 0: porsi hari shift; bila keduanya 0: cabang utama).
-- - Bon: dipotong di cabang tempat bon dicatat.
-- - Pembayaran gaji dicatat per cabang (commission_payouts.branch_id).
-- Sisa pembulatan selalu masuk ke cabang utama sehingga jumlah semua cabang = total gabungan.
-- =========================================================================

create or replace function payroll_split(p_barber text, p_month text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  g jsonb; b barbers%rowtype; v_home text; v_primary text; v_branches text[]; br text;
  v_days_all int; v_rev_all numeric;
  v_base_all numeric; v_prot_all numeric; v_bonus_all numeric;
  v_base_rest numeric := 0; v_prot_rest numeric := 0; v_bonus_rest numeric := 0;
  v_rev numeric; v_comm numeric; v_cnt int; v_days int; v_full int; v_min int; v_forgot int;
  v_base numeric; v_prot numeric; v_bonus numeric; v_total numeric; v_adv numeric; v_adv_cnt int; v_net numeric;
  v_paid numeric; v_unpaid numeric; v_pbase numeric; v_pcomm numeric; v_pbonus numeric;
  v_order text[]; res jsonb := '[]'::jsonb; v_share numeric;
begin
  g := payroll_calc(p_barber, p_month);
  select * into b from barbers where id = p_barber;
  v_home := coalesce(b.branch_id, '');

  select array_agg(k order by k) into v_branches from (
    select coalesce(t.branch_id, v_home) k
      from transaction_items i join transactions t on t.id = i.transaction_id
     where i.barber_id = p_barber and i.item_type = 'service' and t.status = 'paid' and left(t.created_at, 7) = p_month
    union select coalesce(sh.branch_id, v_home) from barber_shifts sh
     where sh.barber_id = p_barber and to_char(sh.shift_date, 'YYYY-MM') = p_month
    union select coalesce(a.branch_id, v_home) from employee_advances a
     where a.barber_id = p_barber and a.deduct_month = p_month and a.status = 'active'
    union select coalesce(cp.branch_id, v_home) from commission_payouts cp
     where cp.barber_id = p_barber and cp.period_month = p_month
    union select v_home where v_home <> ''
  ) x;
  v_branches := coalesce(v_branches, array['']);

  -- satu cabang: sama persis dengan perhitungan gabungan
  if array_length(v_branches, 1) = 1 then
    return jsonb_build_array(g || jsonb_build_object('branch_id', nullif(v_branches[1], ''), 'branch_count', 1,
      'base_salary_full', g->'base_salary', 'protection_full', g->'protection', 'bonus_full', g->'bonus',
      'service_revenue_all', g->'service_revenue', 'shift_days_all', g->'shift_days'));
  end if;

  v_primary := case when v_home = any(v_branches) then v_home else v_branches[1] end;
  v_base_all := (g->>'base_salary')::numeric;
  v_prot_all := (g->>'protection')::numeric;
  v_bonus_all := (g->>'bonus')::numeric;
  v_rev_all := (g->>'service_revenue')::numeric;
  select count(*) into v_days_all from (
    select distinct shift_date, coalesce(branch_id, v_home) from barber_shifts
     where barber_id = p_barber and to_char(shift_date, 'YYYY-MM') = p_month) d;

  -- cabang utama terakhir agar menerima sisa pembulatan
  v_order := array_remove(v_branches, v_primary) || v_primary;
  foreach br in array v_order loop
    select coalesce(sum(i.subtotal), 0), coalesce(sum(i.commission_amount), 0), count(*)
      into v_rev, v_comm, v_cnt
      from transaction_items i join transactions t on t.id = i.transaction_id
     where i.barber_id = p_barber and i.item_type = 'service' and t.status = 'paid'
       and left(t.created_at, 7) = p_month and coalesce(t.branch_id, v_home) = br;

    select count(*), count(*) filter (where m >= 480), coalesce(sum(m), 0), coalesce(sum(f), 0)
      into v_days, v_full, v_min, v_forgot
      from (select shift_date, sum(coalesce(duration_minutes, 0)) m, count(*) filter (where forgot_close) f
              from barber_shifts where barber_id = p_barber and to_char(shift_date, 'YYYY-MM') = p_month
               and coalesce(branch_id, v_home) = br
             group by shift_date) x;

    if br = v_primary then
      v_base := v_base_all - v_base_rest;
      v_prot := v_prot_all - v_prot_rest;
      v_bonus := v_bonus_all - v_bonus_rest;
    else
      v_base := case when v_days_all > 0 then round(v_base_all * v_days / v_days_all) else 0 end;
      v_share := case when v_rev_all > 0 then v_rev / v_rev_all
                      when v_days_all > 0 then v_days::numeric / v_days_all else 0 end;
      v_prot := round(v_prot_all * v_share);
      v_bonus := round(v_bonus_all * v_share);
      v_base_rest := v_base_rest + v_base;
      v_prot_rest := v_prot_rest + v_prot;
      v_bonus_rest := v_bonus_rest + v_bonus;
    end if;
    v_total := v_base + v_comm + v_prot + v_bonus;

    select coalesce(sum(amount), 0), count(*) into v_adv, v_adv_cnt
      from employee_advances where barber_id = p_barber and deduct_month = p_month and status = 'active'
       and coalesce(branch_id, v_home) = br;
    v_net := greatest(v_total - v_adv, 0);

    select coalesce(sum(total_paid) filter (where status = 'paid'), 0),
           coalesce(sum(total_paid) filter (where status <> 'paid'), 0),
           coalesce(sum(base_salary), 0), coalesce(sum(total_commission), 0), coalesce(sum(bonus_amount), 0)
      into v_paid, v_unpaid, v_pbase, v_pcomm, v_pbonus
      from commission_payouts where barber_id = p_barber and period_month = p_month
       and coalesce(branch_id, v_home) = br;

    res := jsonb_build_array(g || jsonb_build_object(
      'branch_id', nullif(br, ''), 'branch_count', array_length(v_branches, 1), 'is_primary_branch', br = v_primary,
      'service_count', v_cnt, 'service_revenue', v_rev, 'service_revenue_all', v_rev_all,
      'base_salary', v_base, 'base_salary_full', v_base_all, 'commission', v_comm,
      'protection', v_prot, 'protection_full', v_prot_all, 'bonus', v_bonus, 'bonus_full', v_bonus_all,
      'shift_days', v_days, 'shift_full_days', v_full, 'shift_minutes', v_min, 'shift_forgot', v_forgot,
      'shift_days_all', v_days_all,
      'total', v_total, 'paid', v_paid, 'recorded_unpaid', v_unpaid,
      'advance', v_adv, 'advance_count', v_adv_cnt, 'net_total', v_net,
      'advance_excess', greatest(v_adv - v_total, 0),
      'remaining', greatest(v_net - v_paid - v_unpaid, 0),
      'overpaid', greatest(v_paid + v_unpaid - v_net, 0),
      'remaining_base', greatest(v_base - v_pbase, 0),
      'remaining_commission', greatest(v_comm + v_prot - v_pcomm, 0),
      'remaining_bonus', greatest(v_bonus - v_pbonus, 0))) || res;
  end loop;
  return res;
end $$;
revoke all on function payroll_split(text, text) from public, anon, authenticated;

-- Daftar gaji: satu baris per staf per cabang
create or replace function payroll_rows(p_month text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; v_branch text; v_my text; res jsonb := '[]'::jsonb; r record; x jsonb; v_mgr boolean;
begin
  v_role := app_assert(array['owner','manager','admin','barber']);
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  if v_role <> 'owner' and not has_module('commissions') then
    if v_my is null then raise exception 'Akses ditolak: hak akses modul "commissions" tidak diberikan untuk akun Anda.'; end if;
  end if;
  v_branch := my_branch();
  v_mgr := v_role = 'manager' and has_module('commissions');
  for r in select b.id from barbers b order by b.name loop
    if v_role <> 'owner' and not v_mgr and r.id is distinct from v_my then continue; end if;
    for x in select value from jsonb_array_elements(payroll_split(r.id, p_month)) loop
      if v_role = 'owner' or r.id = v_my or (v_mgr and (v_branch is null or x->>'branch_id' = v_branch)) then
        res := res || jsonb_build_array(x);
      end if;
    end loop;
  end loop;
  return res;
end $$;

-- Pencatatan pembayaran gaji per cabang
do $do$
declare d text;
  v_old1 text := $a$    v_calc := payroll_calc(payload->>'barber_id', v_month);
    if my_branch() is not null and (v_calc->>'branch_id') is distinct from my_branch() then
      raise exception 'Anda hanya dapat mencatat gaji staf di cabang Anda.';
    end if;
$a$;
  v_new1 text := $a$    v_branch := coalesce(nullif(payload->>'branch_id', ''), (select branch_id from barbers where id = payload->>'barber_id'), '');
    if my_branch() is not null and v_branch is distinct from my_branch() then
      raise exception 'Anda hanya dapat mencatat gaji staf di cabang Anda.';
    end if;
    select value into v_calc from jsonb_array_elements(payroll_split(payload->>'barber_id', v_month))
     where coalesce(value->>'branch_id', '') = v_branch;
    if v_calc is null then
      raise exception 'Tidak ada gaji staf ini di cabang tersebut untuk bulan %.', v_month;
    end if;
    v_branch := nullif(v_branch, '');
$a$;
  v_old2 text := $a$  v_branch := coalesce(my_branch(), nullif(payload->>'branch_id', ''), (select branch_id from barbers where id = payload->>'barber_id'));$a$;
  v_new2 text := $a$  if v_month is null then
    v_branch := coalesce(my_branch(), nullif(payload->>'branch_id', ''), (select branch_id from barbers where id = payload->>'barber_id'));
  end if;$a$;
begin
  d := pg_get_functiondef('public.create_commission_payout(jsonb)'::regprocedure);
  if position('payroll_split' in d) > 0 then return; end if;
  if position(v_old1 in d) = 0 or position(v_old2 in d) = 0 then raise exception 'Anchor create_commission_payout'; end if;
  d := replace(replace(d, v_old1, v_new1), v_old2, v_new2);
  execute d;
end $do$;
