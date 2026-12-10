-- Tes pengumuman platform untuk semua toko.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare a jsonb;
begin
  -- 1. belum ada pengumuman
  delete from platform_settings where key like 'announcement_%';
  if public_announcement() is not null then raise exception 'TES GAGAL 1: %', public_announcement(); end if;

  -- 2. simpan pengumuman dengan tanggal berakhir: tampil untuk semua toko dan halaman masuk
  perform platform_set_announcement(jsonb_build_object('text', '  Pemeliharaan server 15 Desember 21.15-22.15 WIB.  ',
    'level', 'warning', 'until', (today_wib()::date + 5)::text));
  a := public_announcement();
  if a->>'text' <> 'Pemeliharaan server 15 Desember 21.15-22.15 WIB.' or a->>'level' <> 'warning'
     or a->>'until' <> to_char(today_wib()::date + 5, 'YYYY-MM-DD') then
    raise exception 'TES GAGAL 2: %', a;
  end if;
  if not has_function_privilege('anon', 'public_announcement()', 'execute')
     or not has_function_privilege('authenticated', 'public_announcement()', 'execute') then
    raise exception 'TES GAGAL 2: pengumuman tidak bisa dibaca aplikasi';
  end if;

  -- 3. hanya service_role (edge function pengelola platform) yang boleh menyimpan
  if has_function_privilege('authenticated', 'platform_set_announcement(jsonb)', 'execute')
     or has_function_privilege('anon', 'platform_set_announcement(jsonb)', 'execute') then
    raise exception 'TES GAGAL 3: pengguna biasa bisa mengubah pengumuman';
  end if;

  -- 4. masukan tidak valid ditolak
  begin
    perform platform_set_announcement(jsonb_build_object('text', repeat('x', 301)));
    raise exception 'TES GAGAL 4: teks terlalu panjang diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform platform_set_announcement(jsonb_build_object('text', 'Halo', 'until', (today_wib()::date - 1)::text));
    raise exception 'TES GAGAL 4: tanggal lewat diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform platform_set_announcement(jsonb_build_object('text', 'Halo', 'level', 'merah'));
    raise exception 'TES GAGAL 4: jenis tidak dikenal diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  if public_announcement()->>'text' <> 'Pemeliharaan server 15 Desember 21.15-22.15 WIB.' then
    raise exception 'TES GAGAL 4: pengumuman lama berubah';
  end if;

  -- 5. sudah lewat tanggalnya: tidak tampil lagi
  update platform_settings set value = (today_wib()::date - 1)::text where key = 'announcement_until';
  if public_announcement() is not null then raise exception 'TES GAGAL 5: pengumuman kedaluwarsa masih tampil'; end if;

  -- 6. tanpa tanggal berakhir: tampil terus; teks kosong menghapus
  perform platform_set_announcement(jsonb_build_object('text', 'Fitur baru: booking otomatis.'));
  a := public_announcement();
  if a->>'level' <> 'info' or a ? 'until' and a->'until' <> 'null'::jsonb then raise exception 'TES GAGAL 6: %', a; end if;
  perform platform_set_announcement(jsonb_build_object('text', ''));
  if public_announcement() is not null then raise exception 'TES GAGAL 6: pengumuman tidak terhapus'; end if;

  raise notice 'Tes pengumuman platform: SEMUA LULUS';
end $test$;
