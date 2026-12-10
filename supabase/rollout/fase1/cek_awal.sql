-- Fase 1: pemeriksaan awal produksi. HANYA MEMBACA (tidak mengunci, tidak mengubah apa pun).
-- Hasilnya satu baris JSON untuk dibandingkan dengan syarat di docs/fase-1-produksi.md.
select jsonb_build_object(
  'versi_server', current_setting('server_version'),
  'migrasi_terakhir', (select max(version) from supabase_migrations.schema_migrations),
  'migrasi_setelah_20261207090000', (select coalesce(jsonb_agg(version || ' ' || coalesce(name, '') order by version), '[]')
                                     from supabase_migrations.schema_migrations where version > '20261207090000'),
  'jumlah_migrasi', (select count(*) from supabase_migrations.schema_migrations),
  'tabel_tenants_ada', to_regclass('public.tenants') is not null,
  'schema_cadangan_ada', to_regnamespace('cadangan_fase1') is not null,
  'role_barbersync_app_ada', exists (select 1 from pg_roles where rolname = 'barbersync_app'),
  'kolom_tenant_id', (select count(*) from information_schema.columns
                      where table_schema = 'public' and column_name = 'tenant_id'),
  'jumlah_tabel_public', (select count(*) from pg_tables where schemaname = 'public'),
  'tabel_public', (select jsonb_agg(tablename order by tablename) from pg_tables where schemaname = 'public'),
  'jumlah_fungsi_public', (select count(*) from pg_proc where pronamespace = 'public'::regnamespace),
  'pemilik_fungsi', (select jsonb_object_agg(o, n) from (select pg_get_userbyid(proowner) o, count(*) n
                     from pg_proc where pronamespace = 'public'::regnamespace group by 1) x),
  'policy', (select coalesce(jsonb_agg(tablename || ':' || policyname order by 1), '[]') from pg_policies where schemaname = 'public'),
  'akun_staf', (select jsonb_object_agg(s, n) from (select status s, count(*) n from public.profiles group by 1) x),
  'nama_toko', (select value from public.shop_settings where key = 'shop_name'),
  'baris', (select jsonb_object_agg(relname, n_live_tup) from pg_stat_user_tables where schemaname = 'public'),
  'ukuran_database', pg_size_pretty(pg_database_size(current_database()))
) as cek_awal;
