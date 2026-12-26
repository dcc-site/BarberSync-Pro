-- Stok produk per cabang.
--
-- Sebelumnya satu toko punya satu angka stok (products.stock) dan stock_logs tidak mencatat cabang.
-- Sekarang:
-- * product_stocks: stok tiap produk di tiap cabang. products.stock tetap ada sebagai JUMLAH semua
--   cabang (dipakai aplikasi versi lama), dan hanya ditulis oleh stock_move() dan save_product().
-- * Penjualan mengurangi stok cabang transaksi; void mengembalikan ke cabang tempat produk terjual.
-- * stock_logs.branch_id: cabang setiap perubahan stok, dan stock_after = sisa di cabang itu.
--   Log sebelum migrasi ini tetap tanpa cabang (stock_after-nya masih stok seluruh toko).
-- * transfer_product_stock(): memindahkan stok antar cabang (Owner).
-- * Owner bisa mengubah stok semua cabang; Manajer dan Kasir hanya cabang tempatnya bertugas.
-- * products.is_unlimited menggantikan tanda "stok 999999", yang rusak setelah produknya terjual.
--
-- Pembagian stok lama: migrasi ini menaruh seluruh stok toko di satu cabang utama (cabang aktif yang
-- paling lama dibuat) sebagai titik awal. Sesuai keputusan Owner (26 Desember 2026), angka tiap cabang
-- diisi dari hitungan fisik memakai supabase/rollout/stok-cabang/isi_hitungan.sql, dijalankan dalam
-- transaksi yang sama dengan migrasi ini, sehingga angka sementara tidak pernah terlihat di produksi.
-- Toko satu cabang tidak merasakan perubahan apa pun.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

-- ---------------------------------------------------------------------------------------------
-- Tabel
-- ---------------------------------------------------------------------------------------------
-- branch_id kosong hanya untuk toko yang belum punya cabang; pindah ke cabang pertama yang dibuat.
create table product_stocks (
  tenant_id text not null default app_tenant_id() references tenants(id),
  product_id text not null,
  branch_id text,
  stock int not null default 0 check (stock >= 0),
  constraint product_stocks_key unique nulls not distinct (tenant_id, product_id, branch_id),
  constraint product_stocks_product_id_fkey foreign key (tenant_id, product_id)
    references products(tenant_id, id) on delete cascade,
  constraint product_stocks_branch_id_fkey foreign key (tenant_id, branch_id)
    references branches(tenant_id, id) on delete cascade
);
create index idx_product_stocks_branch on product_stocks (tenant_id, branch_id);
alter table product_stocks enable row level security;
revoke all on product_stocks from anon, authenticated;
grant select, insert, update, delete on product_stocks to service_role;
grant select, insert, update, delete on product_stocks to barbersync_app;
create policy tenant_isolation on product_stocks to barbersync_app
  using (tenant_id = (select app_tenant_id())) with check (tenant_id = (select app_tenant_id()));

alter table stock_logs add column branch_id text;
alter table stock_logs add constraint stock_logs_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
create index idx_stock_logs_branch on stock_logs (tenant_id, branch_id);

-- Produk tak terbatas yang sudah terjual tersisa sedikit di bawah 999999.
alter table products add column is_unlimited boolean not null default false;
update products set is_unlimited = true, stock = 999999 where stock >= 900000;

-- ---------------------------------------------------------------------------------------------
-- Titik awal stok lama (lihat catatan di atas)
-- ---------------------------------------------------------------------------------------------
insert into product_stocks(tenant_id, product_id, branch_id, stock)
select p.tenant_id, p.id,
       (select b.id from branches b where b.tenant_id = p.tenant_id
         order by b.is_active desc, b.created_at, b.id limit 1),
       greatest(p.stock, 0)
  from products p where not p.is_unlimited;
update products set stock = 0 where stock < 0;

-- Catatan pembuka, hanya untuk toko dengan beberapa cabang.
insert into stock_logs(id, tenant_id, product_id, branch_id, change_type, qty_change, stock_after, reference_id, notes)
select gen_id('STK'), s.tenant_id, s.product_id, s.branch_id, 'branch_opening', 0, s.stock, 'STOK-CABANG',
       'Stok toko mulai dicatat per cabang'
  from product_stocks s
 where s.stock > 0 and (select count(*) from branches b where b.tenant_id = s.tenant_id) > 1;

-- ---------------------------------------------------------------------------------------------
-- Fungsi bantu (tidak bisa dipanggil langsung dari aplikasi)
-- ---------------------------------------------------------------------------------------------
create function default_stock_branch() returns text
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
  select id from branches order by is_active desc, created_at, id limit 1
$$;

-- Cabang yang stoknya dipakai. Tanpa pilihan: satu-satunya cabang aktif.
create function stock_branch(p_branch text) returns text
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare v text := nullif(p_branch, '');
begin
  if v is not null then
    if not exists (select 1 from branches where id = v) then raise exception 'Cabang tidak ditemukan.'; end if;
    return v;
  end if;
  if (select count(*) from branches where is_active) > 1 then
    raise exception 'Stok sekarang dicatat per cabang. Pilih cabangnya dulu (muat ulang aplikasi bila pilihan cabang belum tampil).';
  end if;
  return coalesce(single_active_branch(), default_stock_branch());
end $$;

-- Owner: cabang mana saja. Staf lain: hanya cabang tempatnya bertugas hari ini.
create function stock_branch_for(p_role text, p_branch text) returns text
language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare v_mine text;
begin
  if p_role = 'owner' then return stock_branch(p_branch); end if;
  v_mine := my_work_branch();
  if v_mine is null then
    if exists (select 1 from branches where is_active) then
      raise exception 'Akun Anda belum ditugaskan ke cabang. Hubungi Owner untuk mengatur penugasan cabang.';
    end if;
    return default_stock_branch();
  end if;
  if coalesce(p_branch, '') not in ('', v_mine) then
    raise exception 'Anda hanya bisa mengubah stok cabang tempat Anda bertugas.';
  end if;
  return v_mine;
end $$;

create function branch_stock(p_product text, p_branch text) returns int
language sql stable security definer set search_path to 'public', 'pg_temp' as $$
  select coalesce((select stock from product_stocks
                    where product_id = p_product and branch_id is not distinct from p_branch), 0)
$$;

-- Satu-satunya jalan perubahan stok: ubah stok cabang, hitung ulang jumlah toko, catat log.
-- Mengembalikan sisa di cabang itu, atau null bila produknya tidak ada.
create function stock_move(p_product text, p_branch text, p_delta int, p_type text, p_ref text, p_notes text,
                           p_at text default null) returns int
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare p products%rowtype; v_after int;
begin
  select * into p from products where id = p_product for update;
  if not found then return null; end if;
  if p.is_unlimited then
    v_after := 999999;
  else
    v_after := branch_stock(p_product, p_branch) + p_delta;
    if v_after < 0 then
      raise exception 'Stok "%" tidak boleh kurang dari 0 (tersisa % di cabang ini).', p.name, v_after - p_delta;
    end if;
    insert into product_stocks(product_id, branch_id, stock) values (p_product, p_branch, v_after)
      on conflict on constraint product_stocks_key do update set stock = excluded.stock;
    update products set stock = (select sum(s.stock) from product_stocks s where s.product_id = p_product)
     where id = p_product;
  end if;
  insert into stock_logs(id, product_id, branch_id, change_type, qty_change, stock_after, reference_id, notes, created_at)
  values (gen_id('STK'), p_product, p_branch, p_type, p_delta, v_after, p_ref, p_notes, coalesce(p_at, now_wib()));
  return v_after;
end $$;

-- Cabang pertama sebuah toko menerima stok yang belum bercabang.
create function claim_unassigned_stock() returns trigger
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
  update product_stocks set branch_id = new.id where tenant_id = new.tenant_id and branch_id is null;
  return null;
end $$;

do $$
declare f text;
begin
  foreach f in array array['default_stock_branch()', 'stock_branch(text)', 'stock_branch_for(text,text)', 'branch_stock(text,text)',
                           'stock_move(text,text,int,text,text,text,text)', 'claim_unassigned_stock()'] loop
    execute format('alter function %s owner to barbersync_app', f);
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
create trigger branches_claim_stock after insert on branches for each row execute function claim_unassigned_stock();

-- ---------------------------------------------------------------------------------------------
-- Simpan produk
--   stocks: [{branch_id, stock}] = stok baru cabang yang diisi; cabang yang tidak dikirim tidak berubah.
--   stock (aplikasi lama, satu angka): diterima bila tokonya hanya punya satu cabang aktif.
-- ---------------------------------------------------------------------------------------------
create or replace function save_product(payload jsonb) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_cost numeric := coalesce(nullif(payload->>'cost_price', '')::numeric, 0);
  v_sell numeric := coalesce(nullif(payload->>'sell_price', '')::numeric, 0);
  v_unl boolean := coalesce(payload->>'is_unlimited', 'false') = 'true';
  v_stock int; v_min int := coalesce(nullif(payload->>'min_stock', '')::numeric, 0);
  v_active boolean := coalesce(payload->>'is_active', 'true') <> 'false';
  v_ctype text := coalesce(nullif(payload->>'commission_type', ''), 'fixed');
  v_cval numeric := coalesce(nullif(payload->>'commission_value', '')::numeric, 0);
  v_prev products%rowtype; v_name text; v_sku text; v_role text; v_isnew boolean := v_id is null;
  v_branch text; v_delta int; r record;
begin
  v_role := app_assert(array['owner','manager']); perform require_module('products');
  select name into v_name from profiles where id = auth.uid();
  if trim(coalesce(payload->>'name', '')) = '' then raise exception 'Nama produk wajib diisi.'; end if;
  v_stock := case when v_unl then 999999 else coalesce(nullif(payload->>'stock', '')::numeric, 0) end;
  if v_cost < 0 or v_sell < 0 or (not v_unl and v_stock < 0) or v_min < 0 then
    raise exception 'Harga dan stok produk tidak boleh negatif.';
  end if;

  if v_ctype not in ('fixed', 'percent') or v_cval < 0 then raise exception 'Komisi produk tidak valid.'; end if;
  if v_ctype = 'percent' and v_cval > 100 then raise exception 'Komisi produk maksimal 100%%.'; end if;
  if v_ctype = 'fixed' and v_cval > v_sell then raise exception 'Komisi produk tidak boleh melebihi harga jual.'; end if;

  if v_isnew then
    v_id := gen_id('PRD');
    v_sku := coalesce(nullif(payload->>'sku', ''), 'SKU-' || floor(100 + random() * 900)::int);
    insert into products(id, name, sku, category, cost_price, sell_price, stock, min_stock, is_active, commission_type, commission_value, is_unlimited)
    values (v_id, trim(payload->>'name'), v_sku, coalesce(nullif(payload->>'category', ''), 'Styling'),
            v_cost, v_sell, case when v_unl then 999999 else 0 end, v_min, v_active, v_ctype, v_cval, v_unl);
  else
    select * into v_prev from products where id = v_id for update;
    if not found then raise exception 'Produk tidak ditemukan.'; end if;
    if v_unl <> v_prev.is_unlimited then
      if v_role <> 'owner' and (select count(*) from branches where is_active) > 1 then
        raise exception 'Hanya Owner yang bisa mengubah pilihan Stok Tak Terbatas, karena berlaku untuk semua cabang.';
      end if;
      if v_unl then
        for r in select s.branch_id, s.stock from product_stocks s where s.product_id = v_id and s.stock > 0 loop
          perform stock_move(v_id, r.branch_id, -r.stock, 'adjustment', 'MANUAL', 'Diubah menjadi stok tak terbatas oleh ' || v_name);
        end loop;
      end if;
      update products set is_unlimited = v_unl, stock = case when v_unl then 999999 else 0 end where id = v_id;
    end if;
    update products
       set name = trim(payload->>'name'), sku = coalesce(payload->>'sku', ''),
           category = coalesce(nullif(payload->>'category', ''), 'Styling'),
           cost_price = v_cost, sell_price = v_sell, min_stock = v_min, is_active = v_active,
           commission_type = case when payload ? 'commission_value' then v_ctype else commission_type end,
           commission_value = case when payload ? 'commission_value' then v_cval else commission_value end
     where id = v_id;
  end if;

  if not v_unl then
    if jsonb_typeof(payload->'stocks') = 'array' then
      for r in select x->>'branch_id' as branch_id, nullif(x->>'stock', '')::numeric as stock from jsonb_array_elements(payload->'stocks') x loop
        if r.stock is null or r.stock < 0 or r.stock <> trunc(r.stock) then
          raise exception 'Stok tiap cabang harus bilangan bulat dan tidak boleh negatif.';
        end if;
        v_branch := stock_branch_for(v_role, r.branch_id);
        v_delta := r.stock - branch_stock(v_id, v_branch);
        if v_delta <> 0 then
          perform stock_move(v_id, v_branch, v_delta, case when v_isnew then 'restock' else 'adjustment' end,
            case when v_isnew then 'INIT' else 'MANUAL' end,
            case when v_isnew then 'Stok awal produk baru' else 'Penyesuaian stok produk oleh ' || v_name end);
        end if;
      end loop;
    elsif payload ? 'stock' then
      v_delta := v_stock - (select p.stock from products p where p.id = v_id);
      if v_delta <> 0 then
        perform stock_move(v_id, stock_branch_for(v_role, null), v_delta, case when v_isnew then 'restock' else 'adjustment' end,
          case when v_isnew then 'INIT' else 'MANUAL' end,
          case when v_isnew then 'Stok awal produk baru' else 'Penyesuaian stok produk oleh ' || v_name end);
      end if;
    end if;
  end if;
  return jsonb_build_object('success', true, 'message',
    case when v_isnew then 'Produk baru berhasil ditambahkan.' else 'Data produk berhasil diperbarui.' end);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Tambah/kurangi stok satu cabang, dan pindah stok antar cabang
-- ---------------------------------------------------------------------------------------------
drop function adjust_product_stock(text, numeric, text);
create function adjust_product_stock(p_id text, p_qty numeric, p_notes text default null, p_branch_id text default null) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare v_role text; v_branch text; v_next int; p products%rowtype;
begin
  v_role := app_assert(array['owner','manager','admin']); perform require_module('products');
  if p_qty is null or p_qty = 0 or p_qty <> trunc(p_qty) then raise exception 'Jumlah perubahan stok tidak valid.'; end if;
  select * into p from products where id = p_id for update;
  if not found then raise exception 'Produk tidak ditemukan.'; end if;
  if p.is_unlimited then raise exception 'Stok produk ini tak terbatas, jadi tidak perlu ditambah.'; end if;
  v_branch := stock_branch_for(v_role, p_branch_id);
  v_next := stock_move(p_id, v_branch, p_qty::int, case when p_qty > 0 then 'restock' else 'adjustment' end, 'ADJ',
    coalesce(nullif(p_notes, ''), case when p_qty > 0 then 'Restock barang masuk' else 'Penyesuaian stok' end));
  return jsonb_build_object('success', true, 'message', 'Stok ' ||
    coalesce((select name from branches where id = v_branch) || ' ', '') || 'berhasil diperbarui menjadi ' || v_next);
end $$;
alter function adjust_product_stock(text, numeric, text, text) owner to barbersync_app;
revoke all on function adjust_product_stock(text, numeric, text, text) from public, anon;
grant execute on function adjust_product_stock(text, numeric, text, text) to authenticated;

create function transfer_product_stock(p_id text, p_from text, p_to text, p_qty numeric, p_notes text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare p products%rowtype; v_from branches%rowtype; v_to branches%rowtype; v_ref text; v_note text; v_have int;
begin
  perform app_assert(array['owner']); perform require_module('products');
  if p_qty is null or p_qty <= 0 or p_qty <> trunc(p_qty) then raise exception 'Jumlah yang dipindahkan harus bilangan bulat lebih dari 0.'; end if;
  select * into v_from from branches where id = p_from;
  if not found then raise exception 'Cabang asal tidak ditemukan.'; end if;
  select * into v_to from branches where id = p_to;
  if not found or not v_to.is_active then raise exception 'Cabang tujuan tidak ditemukan atau tidak aktif.'; end if;
  if v_from.id = v_to.id then raise exception 'Cabang asal dan tujuan tidak boleh sama.'; end if;
  select * into p from products where id = p_id for update;
  if not found then raise exception 'Produk tidak ditemukan.'; end if;
  if p.is_unlimited then raise exception 'Stok produk ini tak terbatas, jadi tidak perlu dipindahkan.'; end if;
  v_have := branch_stock(p_id, v_from.id);
  if p_qty > v_have then raise exception 'Stok "%" di % hanya %.', p.name, v_from.name, v_have; end if;
  v_ref := gen_id('TRF');
  v_note := 'Pindah stok ' || v_from.name || ' ke ' || v_to.name || coalesce(': ' || nullif(trim(p_notes), ''), '');
  perform stock_move(p_id, v_from.id, -p_qty::int, 'transfer_out', v_ref, v_note);
  perform stock_move(p_id, v_to.id, p_qty::int, 'transfer_in', v_ref, v_note);
  perform log_activity('TRANSFER_STOCK', p.name || ': ' || p_qty::int || ' pcs dari ' || v_from.name || ' ke ' || v_to.name);
  return jsonb_build_object('success', true, 'message', p_qty::int || ' pcs ' || p.name || ' dipindahkan ke ' || v_to.name || '.');
end $$;
alter function transfer_product_stock(text, text, text, numeric, text) owner to barbersync_app;
revoke all on function transfer_product_stock(text, text, text, numeric, text) from public, anon;
grant execute on function transfer_product_stock(text, text, text, numeric, text) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- Penjualan dan void
-- ---------------------------------------------------------------------------------------------
select pg_temp.tambal('public.create_transaction(jsonb)', $a$v_new_stock int;$a$, $b$v_new_stock int; v_stock_branch text;$b$);
select pg_temp.tambal('public.create_transaction(jsonb)', $a$    if r.q > prod.stock then
      raise exception 'Stok produk "%" tidak mencukupi (tersisa %).', prod.name, prod.stock;
    end if;$a$, $b$    v_stock_branch := stock_branch(v_branch);
    if not prod.is_unlimited and r.q > branch_stock(r.pid, v_stock_branch) then
      raise exception 'Stok produk "%"% tidak mencukupi (tersisa %).', prod.name,
        coalesce(' di ' || (select name from branches where id = v_stock_branch), ''), branch_stock(r.pid, v_stock_branch);
    end if;$b$);
select pg_temp.tambal('public.create_transaction(jsonb)', $a$      update products set stock = stock - v_qty where id = it->>'item_id' returning stock into v_new_stock;
      insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes, created_at)
      values (gen_id('STK'), it->>'item_id', 'sale', -v_qty, v_new_stock, v_inv,
              'Penjualan POS (' || v_inv || ')', v_now);$a$,
$b$      perform stock_move(it->>'item_id', v_stock_branch, -v_qty::int, 'sale', v_inv, 'Penjualan POS (' || v_inv || ')', v_now);$b$);
select pg_temp.tambal('public.create_transaction(jsonb)', $a$v_new_stock int; $a$, '');

select pg_temp.tambal('public.void_transaction(text,text)', $a$    update products set stock = stock + it.qty where id = it.item_id returning stock into v_new;
    if found then
      insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes, created_at)
      values (gen_id('STK'), it.item_id, 'void_return', it.qty, v_new, t.invoice_no,
              'Void transaksi ' || t.invoice_no || case when coalesce(p_reason, '') <> '' then ': ' || p_reason else '' end,
              v_now);
    end if;$a$, $b$    -- kembali ke cabang tempat produk terjual (transaksi lama: log-nya belum mencatat cabang)
    perform stock_move(it.item_id,
      coalesce((select l.branch_id from stock_logs l where l.reference_id = t.invoice_no and l.product_id = it.item_id
                 and l.change_type = 'sale' and l.branch_id is not null limit 1), t.branch_id, default_stock_branch()),
      it.qty::int, 'void_return', t.invoice_no,
      'Void transaksi ' || t.invoice_no || case when coalesce(p_reason, '') <> '' then ': ' || p_reason else '' end, v_now);$b$);
select pg_temp.tambal('public.void_transaction(text,text)', $a$it record; v_new int;$a$, $b$it record;$b$);

-- ---------------------------------------------------------------------------------------------
-- Hapus cabang dan data aplikasi
-- ---------------------------------------------------------------------------------------------
select pg_temp.tambal('public.delete_branch(text)', $a$  delete from branches where id = p_id;$a$, $b$  if exists (select 1 from product_stocks where branch_id = p_id and stock > 0) then
    raise exception 'Cabang ini masih menyimpan stok produk. Pindahkan stoknya ke cabang lain dulu lewat menu Produk.';
  end if;
  if exists (select 1 from stock_logs where branch_id = p_id) then
    raise exception 'Cabang ini sudah punya riwayat stok sehingga tidak bisa dihapus agar laporan tetap utuh. Nonaktifkan cabang saja.';
  end if;
  delete from branches where id = p_id;$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$    'products', (select $a$, $b$    'productStocks', (select coalesce(jsonb_agg(jsonb_build_object('product_id', ps.product_id, 'branch_id', ps.branch_id, 'stock', ps.stock)
        order by ps.product_id, ps.branch_id), '[]'::jsonb) from product_stocks ps),
    'products', (select $b$);
