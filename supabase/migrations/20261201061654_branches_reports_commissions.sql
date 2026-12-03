alter table barbers            add column if not exists branch_id text references branches(id) on delete set null;
alter table transactions       add column if not exists branch_id text references branches(id) on delete set null;
alter table expenses           add column if not exists branch_id text references branches(id) on delete set null;
alter table commission_payouts add column if not exists branch_id text references branches(id) on delete set null;
create index if not exists idx_trx_branch on transactions(branch_id);
create index if not exists idx_exp_branch on expenses(branch_id);

create or replace function my_branch() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when (select role from profiles where id = auth.uid()) = 'owner' then null
              else (select b.branch_id from barbers b where b.user_id = auth.uid() limit 1) end
$$;
revoke all on function my_branch() from public, anon;
grant execute on function my_branch() to authenticated;

do $do$ declare d text; begin
  select pg_get_functiondef('public.get_my_profile()'::regprocedure) into d;
  if position('branchId' in d) = 0 then
    if position($a$'status', p.status,$a$ in d) = 0 then raise exception 'Anchor get_my_profile'; end if;
    d := replace(d, $a$'status', p.status,$a$, $b$'status', p.status, 'branchId', my_branch(),$b$);
    execute d;
  end if;
end $do$;

do $do$ declare d text; begin
  select pg_get_functiondef('public.get_all_app_data()'::regprocedure) into d;
  if position('v_branch' in d) = 0 then
    d := replace(d, E'v_my_barber text;\nbegin', E'v_my_barber text;\n  v_branch text;\nbegin');
    d := replace(d, $a$select id into v_my_barber from barbers where user_id = v_uid limit 1;$a$,
      $b$select id into v_my_barber from barbers where user_id = v_uid limit 1;
  v_branch := my_branch();$b$);
    d := replace(d, E'from transactions t\n        where v_role <> ''barber''', E'from transactions t\n        where (v_branch is null or t.branch_id = v_branch) and (v_role <> ''barber''');
    d := replace(d, E'i.barber_id = v_my_barber)),\n    ''transactionItems''', E'i.barber_id = v_my_barber))),\n    ''transactionItems''');
    d := replace(d, E'from transaction_items i\n        where v_role <> ''barber'' or i.barber_id = v_my_barber)',
      E'from transaction_items i\n        where (v_branch is null or exists (select 1 from transactions tt where tt.id = i.transaction_id and tt.branch_id = v_branch)) and (v_role <> ''barber'' or i.barber_id = v_my_barber))');
    d := replace(d, E'from commission_payouts cp where v_role <> ''barber'' or cp.barber_id = v_my_barber)',
      E'from commission_payouts cp where (v_branch is null or cp.branch_id = v_branch) and (v_role <> ''barber'' or cp.barber_id = v_my_barber))');
    d := replace(d, 'from expenses e)', 'from expenses e where v_branch is null or e.branch_id = v_branch)');
    if position('v_branch is null or t.branch_id' in d) = 0 or position('tt.branch_id' in d) = 0
       or position('cp.branch_id' in d) = 0 or position('e.branch_id' in d) = 0 then
      raise exception 'Anchor get_all_app_data tidak cocok';
    end if;
    execute d;
  end if;
end $do$;

do $do$ declare d text; begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('branch_id' in d) = 0 then
    d := replace(d, E'v_redeem_rp numeric; v_redeemed numeric; v_earned numeric;\nbegin',
                    E'v_redeem_rp numeric; v_redeemed numeric; v_earned numeric;\n  v_branch text;\nbegin');
    d := replace(d, $a$perform pg_advisory_xact_lock(hashtext('bs_create_transaction'));$a$,
      $b$perform pg_advisory_xact_lock(hashtext('bs_create_transaction'));
  v_branch := coalesce(my_branch(), nullif(payload->>'branch_id', ''));
  if v_branch is not null and not exists (select 1 from branches where id = v_branch and is_active) then
    raise exception 'Cabang tidak ditemukan atau tidak aktif.';
  end if;$b$);
    d := replace(d, E'payment_method, cash_received, change_amount, status, created_at)\n  values (v_trx,',
                    E'payment_method, cash_received, change_amount, status, created_at, branch_id)\n  values (v_trx,');
    d := replace(d, E'v_method, v_cash, v_change, ''paid'', v_now);', E'v_method, v_cash, v_change, ''paid'', v_now, v_branch);');
    d := replace(d, $a$'status', 'paid', 'created_at', v_now),$a$, $b$'status', 'paid', 'created_at', v_now, 'branch_id', v_branch),$b$);
    if position('v_now, v_branch)' in d) = 0 or position('created_at, branch_id' in d) = 0 or position(E'''branch_id'', v_branch' in d) = 0 then
      raise exception 'Anchor create_transaction tidak cocok';
    end if;
    execute d;
  end if;
end $do$;

do $do$ declare d text; begin
  select pg_get_functiondef('public.save_barber(jsonb)'::regprocedure) into d;
  if position('branch_id' in d) = 0 then
    d := replace(d, E'v_staff text := case', E'v_branch text := nullif(payload->>''branch_id'', '''');\n  v_staff text := case');
    d := replace(d, $a$if v_name = '' then raise exception 'Nama Staff wajib diisi.'; end if;$a$,
      $b$if v_name = '' then raise exception 'Nama Staff wajib diisi.'; end if;
  if v_branch is not null and not exists (select 1 from branches where id = v_branch) then raise exception 'Cabang tidak ditemukan.'; end if;$b$);
    d := replace(d, 'staff_role = v_staff', 'staff_role = v_staff, branch_id = v_branch');
    d := replace(d, 'salary_protection, staff_role)', 'salary_protection, staff_role, branch_id)');
    d := replace(d, 'v_base, v_prot, v_staff);', 'v_base, v_prot, v_staff, v_branch);');
    if position('branch_id = v_branch' in d) = 0 or position('staff_role, branch_id)' in d) = 0 or position('v_staff, v_branch)' in d) = 0 then
      raise exception 'Anchor save_barber tidak cocok';
    end if;
    execute d;
  end if;
end $do$;

do $do$ declare d text; begin
  select pg_get_functiondef('public.save_expense(jsonb)'::regprocedure) into d;
  if position('branch_id' in d) = 0 then
    d := replace(d, E'v_id text := nullif(payload->>''id'', '''');', E'v_id text := nullif(payload->>''id'', '''');\n  v_branch text := nullif(payload->>''branch_id'', '''');');
    d := replace(d, $a$if v_amount <= 0 then raise exception 'Nominal pengeluaran harus lebih dari 0.'; end if;$a$,
      $b$if v_amount <= 0 then raise exception 'Nominal pengeluaran harus lebih dari 0.'; end if;
  v_branch := coalesce(my_branch(), v_branch);
  if v_branch is not null and not exists (select 1 from branches where id = v_branch) then raise exception 'Cabang tidak ditemukan.'; end if;$b$);
    d := replace(d, 'amount = v_amount, expense_date = v_date', 'amount = v_amount, expense_date = v_date, branch_id = v_branch');
    d := replace(d, 'amount, expense_date, recorded_by)', 'amount, expense_date, recorded_by, branch_id)');
    d := replace(d, 'v_amount, v_date, auth.uid());', 'v_amount, v_date, auth.uid(), v_branch);');
    if position('branch_id = v_branch' in d) = 0 or position('recorded_by, branch_id)' in d) = 0 or position('auth.uid(), v_branch)' in d) = 0 then
      raise exception 'Anchor save_expense tidak cocok';
    end if;
    execute d;
  end if;
end $do$;

do $do$ declare d text; begin
  select pg_get_functiondef('public.create_commission_payout(jsonb)'::regprocedure) into d;
  if position('branch_id' in d) = 0 then
    d := replace(d, E'v_status text := coalesce(nullif(payload->>''status'', ''''), ''paid'');',
      E'v_status text := coalesce(nullif(payload->>''status'', ''''), ''paid'');\n  v_branch text;');
    d := replace(d, $a$if v_comm < 0 or v_bonus < 0 then raise exception 'Nominal komisi dan bonus tidak boleh negatif.'; end if;$a$,
      $b$if v_comm < 0 or v_bonus < 0 then raise exception 'Nominal komisi dan bonus tidak boleh negatif.'; end if;
  v_branch := coalesce(my_branch(), nullif(payload->>'branch_id', ''), (select branch_id from barbers where id = payload->>'barber_id'));$b$);
    d := replace(d, 'status, paid_at, recorded_by)', 'status, paid_at, recorded_by, branch_id)');
    d := replace(d, 'else '''' end, auth.uid());', 'else '''' end, auth.uid(), v_branch);');
    if position('recorded_by, branch_id)' in d) = 0 or position('auth.uid(), v_branch)' in d) = 0 then
      raise exception 'Anchor create_commission_payout tidak cocok';
    end if;
    execute d;
  end if;
end $do$;
