-- Tes kolom tenant_id (multi-tenant langkah 2). Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  v_tables text[] := array[
    'activity_logs', 'appointments', 'barber_schedules', 'barber_shifts', 'barber_slot_days',
    'barber_time_off', 'barbers', 'branches', 'commission_payouts', 'customers',
    'employee_advances', 'expenses', 'payroll_protection', 'permissions', 'product_stocks', 'products',
    'profiles', 'services', 'shop_settings', 'stock_logs', 'transaction_items',
    'transactions', 'user_permissions'];
  t text; n int;
begin
  -- 1. semua tabel punya tenant_id wajib berisi nilai bawaan, dan merujuk ke tenants
  --    (isi nilai bawaannya diuji di tenant_id_default_test.sql)
  foreach t in array v_tables loop
    if not exists (
      select 1 from information_schema.columns
       where table_schema = 'public' and table_name = t and column_name = 'tenant_id'
         and is_nullable = 'NO' and column_default is not null) then
      raise exception 'TES GAGAL 1: kolom tenant_id di % tidak sesuai', t;
    end if;
    if not exists (
      select 1 from pg_constraint
       where conrelid = ('public.' || t)::regclass and contype = 'f'
         and confrelid = 'public.tenants'::regclass) then
      raise exception 'TES GAGAL 1: tenant_id di % tidak merujuk ke tenants', t;
    end if;
    -- 2. data lama (data awal) semuanya masuk tenant utama
    execute format('select count(*) from %I where tenant_id <> %L', t, 'TNT-UTAMA') into n;
    if n > 0 then raise exception 'TES GAGAL 2: % baris di % bukan milik TNT-UTAMA', n, t; end if;
  end loop;

  -- 3. booking_rate_log sengaja tanpa tenant_id
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'booking_rate_log' and column_name = 'tenant_id') then
    raise exception 'TES GAGAL 3: booking_rate_log mendapat tenant_id';
  end if;

  -- 4. data baru tanpa tenant_id otomatis masuk tenant utama
  insert into branches(id, name, address, phone, is_active) values ('BRC-TN1', 'Cabang Tenant', '', '', true);
  if (select tenant_id from branches where id = 'BRC-TN1') <> 'TNT-UTAMA' then
    raise exception 'TES GAGAL 4: data baru tidak masuk tenant utama';
  end if;

  -- 5. tenant yang tidak ada ditolak
  begin
    insert into branches(id, name, address, phone, is_active, tenant_id) values ('BRC-TN2', 'Liar', '', '', true, 'TNT-TIDAK-ADA');
    raise exception 'TES GAGAL 5: tenant tidak dikenal diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 6. tenant yang masih punya data tidak bisa dihapus
  begin
    delete from tenants where id = 'TNT-UTAMA';
    raise exception 'TES GAGAL 6: tenant berisi data bisa dihapus';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  raise notice 'Tes kolom tenant_id: SEMUA LULUS';
end $test$;
