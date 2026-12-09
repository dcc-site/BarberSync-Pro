-- Tes tabel tenants (multi-tenant langkah 1). Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
begin
  -- 1. tenant pertama ada, aktif, dan menjadi default
  if (select count(*) from tenants where is_default) <> 1 then
    raise exception 'TES GAGAL 1: jumlah tenant default bukan 1';
  end if;
  if not exists (select 1 from tenants where id = 'TNT-UTAMA' and slug = 'utama' and status = 'active' and is_default) then
    raise exception 'TES GAGAL 1: tenant TNT-UTAMA tidak sesuai';
  end if;

  -- 2. tidak boleh ada dua tenant default
  begin
    insert into tenants(id, slug, name, is_default) values ('TNT-X2', 'kedua', 'Kedua', true);
    raise exception 'TES GAGAL 2: dua tenant default diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 3. slug harus unik dan berformat huruf kecil-angka-strip
  begin
    insert into tenants(id, slug, name) values ('TNT-X3', 'utama', 'Kembar');
    raise exception 'TES GAGAL 3: slug kembar diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    insert into tenants(id, slug, name) values ('TNT-X4', 'Toko Baru', 'Format salah');
    raise exception 'TES GAGAL 3: slug berspasi/huruf besar diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    insert into tenants(id, slug, name) values ('TNT-X5', 'ab', 'Terlalu pendek');
    raise exception 'TES GAGAL 3: slug 2 huruf diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  insert into tenants(id, slug, name) values ('TNT-X6', 'barber-jaya-2', 'Barber Jaya 2');

  -- 4. status hanya active/suspended, nama tidak boleh kosong
  begin
    insert into tenants(id, slug, name, status) values ('TNT-X7', 'status-aneh', 'Aneh', 'deleted');
    raise exception 'TES GAGAL 4: status tidak dikenal diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    insert into tenants(id, slug, name) values ('TNT-X8', 'tanpa-nama', '  ');
    raise exception 'TES GAGAL 4: nama kosong diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 5. browser (anon / authenticated) tidak punya akses langsung ke tabel
  if has_table_privilege('anon', 'tenants', 'select') or has_table_privilege('authenticated', 'tenants', 'select')
     or has_table_privilege('authenticated', 'tenants', 'insert') then
    raise exception 'TES GAGAL 5: tabel tenants terbuka untuk browser';
  end if;
  if not has_table_privilege('service_role', 'tenants', 'insert') then
    raise exception 'TES GAGAL 5: service_role tidak bisa menulis tenants';
  end if;

  raise notice 'Tes tenants: SEMUA LULUS';
end $test$;
