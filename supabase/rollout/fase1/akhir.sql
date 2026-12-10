-- Fase 1 ke produksi: bagian AKHIR naskah pasang. Memeriksa hasil pemasangan; bila ada
-- yang tidak sesuai, seluruh kiriman dibatalkan. Mode "latihan" selalu dibatalkan di akhir.

create table cadangan_fase1.sidik as select kunci, nilai from _fase1_sidik where tahap = 'sebelum';

do $$
declare
  t text; n int; beda text; ringkas text;
  versi text[] := array['20261209233308', '20261209233456', '20261210001109', '20261210002526',
                        '20261210003347', '20261210004126', '20261210004633'];
begin
  -- Tenant pertama
  if (select count(*) from public.tenants) <> 1
     or not exists (select 1 from public.tenants
                    where id = 'TNT-UTAMA' and slug = 'utama' and is_default and status = 'active') then
    raise exception 'GAGAL: tabel tenants tidak berisi tepat satu tenant TNT-UTAMA aktif';
  end if;

  -- Semua baris lama masuk TNT-UTAMA, tiap tabel punya policy isolasi
  foreach t in array pg_temp.fase1_tabel_toko() loop
    execute format('select count(*) from public.%I where tenant_id is distinct from ''TNT-UTAMA''', t) into n;
    if n > 0 then raise exception 'GAGAL: % baris di % bukan milik TNT-UTAMA', n, t; end if;
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t
                   and policyname = 'tenant_isolation') then
      raise exception 'GAGAL: tabel % tidak punya policy tenant_isolation', t;
    end if;
  end loop;

  -- Pemilik fungsi
  select string_agg(p.proname, ', ') into beda
  from pg_proc p where p.pronamespace = 'public'::regnamespace
    and p.proname not in ('current_tenant_id', 'default_tenant_id', 'app_tenant_id')
    and pg_get_userbyid(p.proowner) <> 'barbersync_app';
  if beda is not null then raise exception 'GAGAL: fungsi bukan milik barbersync_app: %', beda; end if;

  -- Booking tanpa slug tetap ke toko utama
  perform set_config('request.headers', '{}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  if public.app_tenant_id() is distinct from 'TNT-UTAMA' then
    raise exception 'GAGAL: booking tanpa slug tidak mengarah ke TNT-UTAMA';
  end if;
  perform set_config('request.jwt.claims', '', true);

  -- Riwayat migrasi
  if (select count(*) from supabase_migrations.schema_migrations where version = any(versi)) <> 7 then
    raise exception 'GAGAL: riwayat migrasi Fase 1 tidak lengkap';
  end if;

  -- Data dan hasil fungsi aplikasi harus sama persis dengan sebelum
  select string_agg(coalesce(a.kunci, b.kunci), ', ' order by coalesce(a.kunci, b.kunci)) into beda
  from (select * from _fase1_sidik where tahap = 'sebelum') a
  full join (select * from _fase1_sidik where tahap = 'sesudah') b on a.kunci = b.kunci
  where a.nilai is distinct from b.nilai;
  if beda is not null then raise exception 'GAGAL: hasil berubah setelah pemasangan: %', beda; end if;

  select format('%s tabel data dan %s hasil fungsi sama persis; %s akun staf diperiksa',
                count(*) filter (where kunci like 'data:%'),
                count(*) filter (where kunci like 'fungsi:%'),
                count(*) filter (where kunci like 'fungsi:get_my_profile:%'))
    into ringkas from _fase1_sidik where tahap = 'sesudah';

  if current_setting('fase1.mode') = 'latihan' then
    raise exception 'LATIHAN_BERHASIL: %. Semua perubahan dibatalkan (mode latihan).', ringkas;
  end if;
  raise notice 'FASE1_TERPASANG: %', ringkas;
  perform set_config('fase1.ringkas', ringkas, true);
end $$;

select 'FASE1_TERPASANG' as hasil, current_setting('fase1.ringkas') as ringkasan;
