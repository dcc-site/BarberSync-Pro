-- Sidik tahap __TAHAP__: isi tiap tabel dan hasil fungsi aplikasi untuk setiap akun staf serta
-- booking publik, dipanggil sebagai role aplikasi sebenarnya (authenticated / anon).
-- * Kolom/kunci tenant_id diabaikan: Fase 1 memang menambahkannya, isinya diperiksa terpisah.
-- * Tiap panggilan fungsi dibatalkan setelah hasilnya dicatat (get_my_profile menulis log
--   LOGIN), sehingga pemeriksaan tidak meninggalkan jejak dan tidak saling memengaruhi.
do $$
declare
  t text; f text; h text; p record; hasil jsonb := '{}';
begin
  foreach t in array pg_temp.fase1_tabel_toko() || array['booking_rate_log'] loop
    execute format(
      'select md5(coalesce(string_agg(r, E''\n'' order by r), '''')) from (select (to_jsonb(x) - ''tenant_id'')::text r from public.%I x) s',
      t) into h;
    insert into _fase1_sidik values ('__TAHAP__', 'data:' || t, h);
  end loop;

  for p in select id::text id from public.profiles union all select 'anon' order by 1 loop
    foreach f in array case when p.id = 'anon' then array['public_booking_options']
                            else array['get_all_app_data', 'get_my_profile', 'get_live_updates'] end loop
      h := pg_temp.fase1_panggil(f, p.id);
      hasil := hasil || jsonb_build_object(f || ':' || p.id, h);
    end loop;
  end loop;

  insert into _fase1_sidik select '__TAHAP__', 'fungsi:' || key, value #>> '{}' from jsonb_each(hasil);
end $$;
