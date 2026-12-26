-- Mengisi stok awal tiap cabang dari hitungan fisik Owner.
--
-- Cara pakai: isi daftar di bawah, lalu jalankan dalam SATU transaksi dengan migrasinya:
--   begin; <isi 20261226060000_branch_stock.sql> <file ini> commit;
-- Hitung stok saat toko tutup dan pasang sebelum toko buka, agar penjualan di antaranya tidak terlewat.
--
-- Skrip berhenti (tidak ada yang berubah) bila ada produk/cabang yang salah, dobel, negatif, atau belum
-- dihitung di toko mana pun yang punya beberapa cabang aktif. Tulis 0 bila cabang itu tidak punya barangnya.
create temp table hitungan (product_id text, branch_id text, stok int) on commit drop;
insert into hitungan(product_id, branch_id, stok) values
  -- ('PRD-001', 'BRC-001', 10),
  (null, null, null);
delete from hitungan where product_id is null and branch_id is null and stok is null;

do $$
declare k text;
begin
  select string_agg(coalesce(h.product_id, '?') || ' @ ' || coalesce(h.branch_id, '?'), ', ') into k
    from hitungan h left join products p on p.id = h.product_id left join branches b on b.id = h.branch_id
   where p.id is null or b.id is null or p.tenant_id <> b.tenant_id or p.is_unlimited or h.stok is null or h.stok < 0;
  if k is not null then raise exception 'Baris hitungan salah: %', k; end if;
  select string_agg(product_id || ' @ ' || branch_id, ', ') into k
    from (select product_id, branch_id from hitungan group by 1, 2 having count(*) > 1) d;
  if k is not null then raise exception 'Baris hitungan dobel: %', k; end if;
  select string_agg(p.tenant_id || ' ' || p.name || ' @ ' || b.name, ', ' order by p.tenant_id, p.name, b.name) into k
    from products p join branches b on b.tenant_id = p.tenant_id and b.is_active
   where not p.is_unlimited
     and (select count(*) from branches x where x.tenant_id = p.tenant_id and x.is_active) > 1
     and not exists (select 1 from hitungan h where h.product_id = p.id and h.branch_id = b.id);
  if k is not null then raise exception 'Belum dihitung: %', k; end if;
end $$;

-- Cabang yang tidak ada di daftar (misalnya cabang nonaktif) menjadi 0 untuk produk yang dihitung.
with lama as (
  select tenant_id, product_id, branch_id, stock from product_stocks
   where product_id in (select product_id from hitungan)
), baru as (
  select p.tenant_id, h.product_id, h.branch_id, h.stok from hitungan h join products p on p.id = h.product_id
)
insert into stock_logs(id, tenant_id, product_id, branch_id, change_type, qty_change, stock_after, reference_id, notes)
select gen_id('STK'), tenant_id, product_id, branch_id, 'adjustment', coalesce(baru.stok, 0) - coalesce(lama.stock, 0),
       coalesce(baru.stok, 0), 'STOK-CABANG', 'Hitungan fisik saat stok mulai dicatat per cabang'
  from lama full join baru using (tenant_id, product_id, branch_id)
 where coalesce(baru.stok, 0) <> coalesce(lama.stock, 0);

update product_stocks set stock = 0 where product_id in (select product_id from hitungan);
insert into product_stocks(tenant_id, product_id, branch_id, stock)
select p.tenant_id, h.product_id, h.branch_id, h.stok from hitungan h join products p on p.id = h.product_id
on conflict on constraint product_stocks_key do update set stock = excluded.stock;
update products p set stock = (select sum(s.stock) from product_stocks s where s.product_id = p.id)
 where p.id in (select product_id from hitungan);
