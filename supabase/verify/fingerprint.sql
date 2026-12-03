-- Sidik jari struktur database (fungsi, hak akses, kolom, index, constraint, RLS, trigger).
-- Jalankan di database lokal dan di Supabase (SQL Editor); hash yang sama = struktur identik.
select kind, count(*) n, md5(string_agg(item, '|' order by item)) hash from (
  select 'function' kind, p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' || md5(regexp_replace(pg_get_functiondef(p.oid), '\s+', ' ', 'g')) item
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'
  union all
  select 'func_grant', p.proname || ':' || coalesce(array_to_string(array(select x from unnest(p.proacl::text[]) x where x !~ '^(postgres|supabase_admin)=' order by 1), ','), 'default')
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'
  union all
  select 'column', table_name || '.' || column_name || ':' || data_type || ':' || is_nullable || ':' || coalesce(column_default, '')
    from information_schema.columns where table_schema = 'public'
  union all
  select 'index', indexname || ':' || regexp_replace(indexdef, '\s+', ' ', 'g') from pg_indexes where schemaname = 'public'
  union all
  select 'constraint', conrelid::regclass::text || ':' || conname || ':' || pg_get_constraintdef(oid)
    from pg_constraint where connamespace = 'public'::regnamespace
  union all
  select 'rls', relname || ':' || relrowsecurity || ':' || relforcerowsecurity
    from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r'
  union all
  select 'policy', tablename || ':' || policyname from pg_policies where schemaname = 'public'
  union all
  select 'table_grant', table_name || ':' || grantee || ':' || privilege_type
    from information_schema.role_table_grants where table_schema = 'public' and grantee in ('anon', 'authenticated', 'service_role')
  union all
  select 'trigger', tgrelid::regclass::text || ':' || tgname || ':' || md5(pg_get_triggerdef(oid))
    from pg_trigger where not tgisinternal and tgrelid::regclass::text not like '%.%'
) x group by kind order by kind;
