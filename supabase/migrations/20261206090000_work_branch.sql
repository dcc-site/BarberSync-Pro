-- =========================================================================
-- Cabang tugas hari ini mengikuti jadwal yang ditentukan Owner.
-- Sebelumnya my_branch() selalu memakai cabang asal staf (barbers.branch_id), sehingga
-- staf yang dijadwalkan di cabang lain tetap melihat "Cabang Anda" = cabang asal, dan
-- transaksinya di cabang tugas tidak tampil di aplikasinya.
--
-- my_work_branch(): cabang shift yang sedang dibuka -> cabang di jadwal hari ini (bila
-- hari kerja dan cabang diisi) -> cabang asal. Owner: null (semua cabang).
-- Dipakai untuk hal operasional harian (Cabang Anda, data Kasir/transaksi/shift,
-- pengeluaran). my_branch() (cabang asal) tetap dipakai untuk gaji & bon.
-- =========================================================================

create or replace function my_work_branch() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when (select role from profiles where id = auth.uid()) = 'owner' then null else coalesce(
    (select sh.branch_id from barber_shifts sh join barbers b on b.id = sh.barber_id
      where b.user_id = auth.uid() and sh.closed_at is null and sh.branch_id is not null
      order by sh.opened_at desc limit 1),
    (select s.branch_id from barber_schedules s join barbers b on b.id = s.barber_id
      where b.user_id = auth.uid() and s.is_working
        and s.weekday = extract(dow from (now() at time zone 'Asia/Jakarta'))::int
        and s.branch_id is not null and exists (select 1 from branches br where br.id = s.branch_id and br.is_active)
      limit 1),
    my_branch()) end
$$;
revoke all on function my_work_branch() from public, anon;
grant execute on function my_work_branch() to authenticated;

create or replace function _wb_patch(p_fn regprocedure, p_old text, p_new text) returns void
language plpgsql as $$
declare d text := pg_get_functiondef(p_fn);
begin
  if position(p_new in d) > 0 then return; end if;
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor tidak ditemukan / tidak unik di %: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $$;

do $do$
begin
  -- profil: cabang tugas hari ini + cabang asal
  perform _wb_patch('public.get_my_profile()'::regprocedure,
    $a$'branchId', my_branch(),$a$,
    $a$'branchId', my_work_branch(), 'homeBranchId', my_branch(),$a$);

  -- data aplikasi
  perform _wb_patch('public.get_all_app_data()'::regprocedure,
    $a$  v_branch text;
begin$a$,
    $a$  v_branch text;
  v_home text;
begin$a$);
  perform _wb_patch('public.get_all_app_data()'::regprocedure,
    $a$  v_branch := my_branch();
$a$,
    $a$  v_branch := my_work_branch();
  v_home := my_branch();
$a$);
  perform _wb_patch('public.get_all_app_data()'::regprocedure,
    $a$    'serverDate', today_wib(),
$a$,
    $a$    'serverDate', today_wib(),
    'myBranchId', v_branch,
    'homeBranchId', v_home,
$a$);
  -- transaksi: cabang tugas, ditambah transaksi milik sendiri di cabang mana pun
  perform _wb_patch('public.get_all_app_data()'::regprocedure,
    $a$where (v_branch is null or t.branch_id = v_branch) and (v_role <> 'barber'$a$,
    $a$where (v_branch is null or v_role = 'barber' or t.branch_id = v_branch or t.cashier_id = v_uid
               or exists (select 1 from transaction_items ix where ix.transaction_id = t.id and ix.barber_id = v_my_barber))
          and (v_role <> 'barber'$a$);
  perform _wb_patch('public.get_all_app_data()'::regprocedure,
    $a$where (v_branch is null or exists (select 1 from transactions tt where tt.id = i.transaction_id and tt.branch_id = v_branch))$a$,
    $a$where (v_branch is null or v_role = 'barber' or exists (select 1 from transactions tt where tt.id = i.transaction_id
               and (tt.branch_id = v_branch or tt.cashier_id = v_uid
                    or exists (select 1 from transaction_items ix where ix.transaction_id = tt.id and ix.barber_id = v_my_barber))))$a$);
  -- pembayaran gaji: tetap cabang asal (sama dengan payroll_rows), ditambah milik sendiri
  perform _wb_patch('public.get_all_app_data()'::regprocedure,
    $a$where (v_branch is null or cp.branch_id = v_branch)$a$,
    $a$where (v_home is null or cp.branch_id = v_home or cp.barber_id = v_my_barber)$a$);

  -- pembaruan berkala
  perform _wb_patch('public.get_live_updates()'::regprocedure,
    $a$  v_branch := my_branch();$a$,
    $a$  v_branch := my_work_branch();$a$);
  perform _wb_patch('public.get_live_updates()'::regprocedure,
    $a$    'serverDate', today_wib(),
$a$,
    $a$    'serverDate', today_wib(),
    'myBranchId', v_branch,
$a$);

  -- pengeluaran dicatat di cabang tugas
  perform _wb_patch('public.save_expense(jsonb)'::regprocedure,
    $a$v_branch := coalesce(my_branch(), v_branch);$a$,
    $a$v_branch := coalesce(my_work_branch(), v_branch);$a$);

  -- transaksi tanpa shift terbuka: cabang tugas hari ini
  perform _wb_patch('public.create_transaction(jsonb)'::regprocedure,
    $a$where sh_b.id = v_my_shift), my_branch());$a$,
    $a$where sh_b.id = v_my_shift), my_work_branch());$a$);

  -- manajer boleh mengatur shift barber yang bertugas di cabang tugasnya hari ini
  perform _wb_patch('public.shift_target(text)'::regprocedure,
    $a$       and barber_branch_on(v_target, (now() at time zone 'Asia/Jakarta')::date) is distinct from v_branch then$a$,
    $a$       and barber_branch_on(v_target, (now() at time zone 'Asia/Jakarta')::date) is distinct from v_branch
       and barber_branch_on(v_target, (now() at time zone 'Asia/Jakarta')::date) is distinct from my_work_branch() then$a$);
end $do$;

drop function _wb_patch(regprocedure, text, text);
