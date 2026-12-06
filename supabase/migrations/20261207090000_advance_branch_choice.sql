-- =========================================================================
-- Cabang bon karyawan dapat dipilih saat mencatat / mengubah bon.
-- Bon dipotong dari gaji di cabang tersebut (lihat payroll_split).
-- - Owner: bebas memilih cabang aktif mana pun.
-- - Manager: hanya cabangnya sendiri.
-- - Tanpa pilihan: sama seperti sebelumnya (cabang manager / cabang utama staf).
-- =========================================================================
do $do$
declare d text;
  v_old1 text := $a$  if not advance_can_manage(v_b) then
    raise exception 'Akses ditolak: Anda tidak dapat mencatat bon karyawan ini.';
  end if;
$a$;
  v_new1 text := $a$  if not advance_can_manage(v_b) then
    raise exception 'Akses ditolak: Anda tidak dapat mencatat bon karyawan ini.';
  end if;
  v_branch := nullif(payload->>'branch_id', '');
  if v_branch is not null then
    if not exists (select 1 from branches where id = v_branch and is_active) then
      raise exception 'Cabang bon tidak ditemukan atau tidak aktif.';
    end if;
    if my_branch() is not null and v_branch <> my_branch() then
      raise exception 'Anda hanya dapat mencatat bon di cabang Anda.';
    end if;
  end if;
$a$;
  v_old2 text := $a$    values (v_id, v_b, coalesce(my_branch(), (select branch_id from barbers where id = v_b)),$a$;
  v_new2 text := $a$    values (v_id, v_b, coalesce(v_branch, my_branch(), (select branch_id from barbers where id = v_b)),$a$;
  v_old3 text := $a$         branch_id = case when v_b = old.barber_id then branch_id else coalesce(my_branch(), (select branch_id from barbers where id = v_b)) end$a$;
  v_new3 text := $a$         branch_id = case when v_branch is not null then v_branch
                          when v_b = old.barber_id then branch_id else coalesce(my_branch(), (select branch_id from barbers where id = v_b)) end$a$;
  v_old4 text := $a$  v_name text; old employee_advances%rowtype;$a$;
  v_new4 text := $a$  v_name text; old employee_advances%rowtype; v_branch text;$a$;
begin
  d := pg_get_functiondef('public.save_employee_advance(jsonb)'::regprocedure);
  if position('Cabang bon tidak ditemukan' in d) > 0 then return; end if;
  if position(v_old1 in d) = 0 or position(v_old2 in d) = 0 or position(v_old3 in d) = 0 or position(v_old4 in d) = 0 then
    raise exception 'Anchor save_employee_advance';
  end if;
  d := replace(replace(replace(replace(d, v_old1, v_new1), v_old2, v_new2), v_old3, v_new3), v_old4, v_new4);
  execute d;
end $do$;
