-- Tes RLS dan aturan sinkron. Setiap blok gagal dengan exception bila aturan dilanggar.
insert into auth.users values ('11111111-1111-1111-1111-111111111111','pemilik@contoh.id'),
  ('22222222-2222-2222-2222-222222222222','penjual@contoh.id'),
  ('33333333-3333-3333-3333-333333333333','asing@contoh.id');

set role authenticated;
-- Pemilik pertama mengklaim toko.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', false);
do $$ begin assert public.claim_store() = 'pemilik'; end $$;
select public.add_member('penjual@contoh.id', 'penjual');

-- Pemilik bisa menulis master dan ledger.
insert into public.variants (id, device_id, product_id, name, price, wholesale_price, updated_at)
values ('aaaaaaaa-0000-4000-8000-000000000001','d1','aaaaaaaa-0000-4000-8000-0000000000ff','Ayam',7000,6000,'2026-12-06T10:00:00Z');
insert into public.variant_movements (id, device_id, variant_id, qty, reason, occurred_at)
values ('bbbbbbbb-0000-4000-8000-000000000001','d1','aaaaaaaa-0000-4000-8000-000000000001',30,'produksi',now());

-- Yang terbaru menang: update lebih lama diabaikan.
insert into public.variants (id, device_id, product_id, name, price, wholesale_price, updated_at)
values ('aaaaaaaa-0000-4000-8000-000000000001','d2','aaaaaaaa-0000-4000-8000-0000000000ff','Ayam lama',6500,6000,'2026-12-06T09:00:00Z')
on conflict (id) do update set name = excluded.name, price = excluded.price, updated_at = excluded.updated_at;
do $$ begin assert (select price from public.variants) = 7000, 'LWW gagal'; end $$;
insert into public.variants (id, device_id, product_id, name, price, wholesale_price, updated_at)
values ('aaaaaaaa-0000-4000-8000-000000000001','d2','aaaaaaaa-0000-4000-8000-0000000000ff','Ayam',7500,6000,'2026-12-06T11:00:00Z')
on conflict (id) do update set price = excluded.price, updated_at = excluded.updated_at;
do $$ begin assert (select price from public.variants) = 7500, 'update baru tidak masuk'; end $$;

-- Ledger: kirim ulang (duplikat) aman, ubah ditolak.
insert into public.variant_movements (id, device_id, variant_id, qty, reason, occurred_at)
values ('bbbbbbbb-0000-4000-8000-000000000001','d1','aaaaaaaa-0000-4000-8000-000000000001',99,'produksi',now())
on conflict (id) do nothing;
do $$ begin assert (select qty from public.variant_movements) = 30; end $$;
do $$ begin
  begin update public.variant_movements set qty = 1; raise exception 'ledger bisa diubah';
  exception when insufficient_privilege then null; end;
end $$;

-- Penjual: boleh transaksi, tidak boleh ubah harga atau membatalkan.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', false);
do $$ begin assert public.claim_store() = 'penjual'; end $$;
insert into public.transactions (id, device_id, transaction_no, cashier_id, subtotal, total, status, transaction_at)
values ('cccccccc-0000-4000-8000-000000000001','d2','HP2-0001','22222222-2222-2222-2222-222222222222',7000,7000,'selesai',now());
do $$ begin
  begin
    insert into public.variants (id, device_id, product_id, name, price, wholesale_price) values (gen_random_uuid(),'d2',gen_random_uuid(),'X',1,1);
    raise exception 'penjual bisa menambah varian';
  exception when insufficient_privilege then null; end;
end $$;
update public.variants set price = 1, updated_at = now() + interval '1 day';
do $$ begin assert (select price from public.variants) = 7500, 'penjual bisa ubah harga'; end $$;
do $$ begin
  begin
    update public.transactions set status = 'dibatalkan', updated_at = now() + interval '1 day';
    raise exception 'penjual bisa membatalkan';
  exception when raise_exception then
    if sqlerrm not like 'Hanya pemilik%' then raise; end if;
  end;
end $$;

-- Pengguna asing tidak bisa melihat atau mengklaim.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', false);
do $$ begin assert (select count(*) from public.transactions) = 0, 'orang asing bisa membaca'; end $$;
do $$ begin
  begin perform public.claim_store(); raise exception 'orang asing bisa klaim';
  exception when raise_exception then if sqlerrm not like 'Akun ini belum terdaftar%' then raise; end if; end;
end $$;

-- Anon tidak punya akses.
reset role;
set role anon;
do $$ begin
  begin perform 1 from public.transactions; raise exception 'anon bisa membaca';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- Pemilik membatalkan: server_updated_at maju untuk ditarik perangkat lain.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', false);
do $$
declare before timestamptz;
begin
  select server_updated_at into before from public.transactions;
  update public.transactions set status = 'dibatalkan', updated_at = now() + interval '1 hour';
  assert (select server_updated_at from public.transactions) > before;
  assert (select count(*) from public.device_codes()) = 1;
end $$;
reset role;
select 'rls_test ok' as hasil;
