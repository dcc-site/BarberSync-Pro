-- Multi-tenant, langkah 2: kolom tenant_id di semua tabel data toko (lihat docs/fase-1-persiapan.md).
-- * Kolom dibuat dengan nilai bawaan 'TNT-UTAMA' (tenant dari langkah 1). PostgreSQL mengisi
--   baris lama dari nilai bawaan tanpa UPDATE, sehingga trigger appointments (yang menghitung
--   ulang harga booking saat baris diubah) tidak terpicu dan data lama tidak berubah.
-- * Data baru dari aplikasi sekarang otomatis masuk tenant utama. Nilai bawaan ini diganti
--   dengan tenant milik user yang login pada langkah berikutnya.
-- * booking_rate_log tidak diberi tenant_id: isinya hanya catatan jumlah booking per alamat IP.

do $$
declare t text;
begin
  foreach t in array array[
    'activity_logs', 'appointments', 'barber_schedules', 'barber_shifts', 'barber_slot_days',
    'barber_time_off', 'barbers', 'branches', 'commission_payouts', 'customers',
    'employee_advances', 'expenses', 'payroll_protection', 'permissions', 'products',
    'profiles', 'services', 'shop_settings', 'stock_logs', 'transaction_items',
    'transactions', 'user_permissions'
  ] loop
    execute format(
      'alter table %I add column if not exists tenant_id text not null default %L references tenants(id)',
      t, 'TNT-UTAMA');
  end loop;
end $$;
