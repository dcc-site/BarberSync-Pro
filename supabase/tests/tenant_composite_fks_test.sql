-- Tes rujukan antar tabel dalam satu tenant (multi-tenant langkah 5 bagian 2). Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  k text;
  u_b uuid := gen_random_uuid();
begin
  -- 0. pengaman: setiap foreign key antar tabel aplikasi memakai tenant_id sebagai kolom pertama
  --    (kecuali rujukan ke tenants itu sendiri, tenants -> plans (daftar paket berlaku untuk semua
  --    toko), dan profiles -> auth.users)
  select string_agg(c.conrelid::regclass::text || '.' || c.conname, ', ') into k
    from pg_constraint c
   where c.contype = 'f' and c.connamespace = 'public'::regnamespace
     and c.confrelid <> 'public.tenants'::regclass
     and not (c.conrelid = 'public.tenants'::regclass and c.confrelid = 'public.plans'::regclass)
     and c.confrelid::regclass::text not like 'auth.%'
     and (select a.attname from pg_attribute a where a.attrelid = c.conrelid and a.attnum = c.conkey[1]) <> 'tenant_id';
  if k is not null then
    raise exception 'TES GAGAL 0: foreign key tanpa tenant_id (rujukan bisa lintas toko): %', k;
  end if;
  -- aturan "set null" tidak boleh mengosongkan tenant_id
  select string_agg(c.conrelid::regclass::text || '.' || c.conname, ', ') into k
    from pg_constraint c
   where c.contype = 'f' and c.connamespace = 'public'::regnamespace and c.confdeltype in ('n', 'd')
     and (c.confdelsetcols is null or exists (
       select 1 from unnest(c.confdelsetcols) n join pg_attribute a on a.attrelid = c.conrelid and a.attnum = n
        where a.attname = 'tenant_id'));
  if k is not null then
    raise exception 'TES GAGAL 0: aturan hapus ikut mengosongkan tenant_id: %', k;
  end if;

  insert into tenants(id, slug, name) values ('TNT-FB', 'fk-b', 'FK B');
  insert into auth.users(id, email) values (u_b, 'fkb@t');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_b, 'Barber FK B', 'fkb@t', 'barber', 'active', 'TNT-FB');
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('BRC-FB', 'Cabang FK B', '', '', true, 'TNT-FB');

  -- 1. rujukan ke cabang toko lain ditolak
  begin
    insert into barbers(id, name, commission_type, commission_value, status, staff_role, branch_id, tenant_id)
    values ('FB-X', 'Lintas', 'percent', 40, 'available', 'barber', 'BRC-001', 'TNT-FB');
    raise exception 'TES GAGAL 1: barber tenant B memakai cabang toko utama';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 2. rujukan ke profil user toko lain ditolak
  begin
    insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id)
    values ('FB-Y', u_b, 'Lintas user', 'percent', 40, 'available', 'barber', 'BRC-001');
    raise exception 'TES GAGAL 2: barber toko utama memakai akun user tenant B';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 3. rujukan dalam tenant sendiri tetap bisa
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id, tenant_id)
  values ('FB-B', u_b, 'Barber B', 'percent', 40, 'available', 'barber', 'BRC-FB', 'TNT-FB');
  insert into employee_advances(id, barber_id, branch_id, amount, advance_date, deduct_month, tenant_id)
  values ('ADV-FB', 'FB-B', 'BRC-FB', 50000, current_date, to_char(current_date, 'YYYY-MM'), 'TNT-FB');

  -- 4. bon karyawan tidak bisa merujuk barber toko lain
  begin
    insert into employee_advances(id, barber_id, amount, advance_date, deduct_month, tenant_id)
    values ('ADV-X', (select id from barbers where tenant_id = 'TNT-UTAMA' limit 1), 50000, current_date, to_char(current_date, 'YYYY-MM'), 'TNT-FB');
    raise exception 'TES GAGAL 4: bon tenant B merujuk barber toko utama';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 5. hapus cabang: rujukan dikosongkan, tenant_id tetap
  delete from branches where id = 'BRC-FB';
  if (select branch_id from barbers where id = 'FB-B') is not null
     or (select tenant_id from barbers where id = 'FB-B') <> 'TNT-FB'
     or (select tenant_id from employee_advances where id = 'ADV-FB') <> 'TNT-FB' then
    raise exception 'TES GAGAL 5: hapus cabang mengubah tenant_id atau tidak mengosongkan branch_id';
  end if;

  -- 6. hapus barber yang punya bon: ditolak, bon tetap ada (sejak migrasi
  --    20261210054759 riwayat tidak lagi ikut terhapus; aplikasi mengarsipkan barber)
  begin
    delete from barbers where id = 'FB-B';
    raise exception 'TES GAGAL 6: barber yang punya bon terhapus langsung';
  exception when foreign_key_violation then null;
  end;
  if not exists (select 1 from employee_advances where id = 'ADV-FB' and tenant_id = 'TNT-FB') then
    raise exception 'TES GAGAL 6: bon hilang atau berpindah tenant';
  end if;

  raise notice 'Tes rujukan dalam satu tenant: SEMUA LULUS';
end $test$;
