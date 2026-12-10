-- Tes kontak platform untuk landing page. Dijalankan otomatis oleh supabase/verify/verify.sh
-- di dalam transaksi yang dibatalkan.
do $test$
begin
  delete from platform_settings where key = 'contact_wa';
  if public_platform_contact()->>'wa' <> '' then raise exception 'TES GAGAL 1: %', public_platform_contact(); end if;
  insert into platform_settings(key, value) values ('contact_wa', '620000000000');
  if public_platform_contact() <> '{"wa":"620000000000"}'::jsonb then raise exception 'TES GAGAL 2: %', public_platform_contact(); end if;
  if not has_function_privilege('anon', 'public_platform_contact()', 'execute') then
    raise exception 'TES GAGAL 3: halaman publik tidak bisa membaca kontak';
  end if;
  raise notice 'Tes kontak platform: SEMUA LULUS';
end $test$;
