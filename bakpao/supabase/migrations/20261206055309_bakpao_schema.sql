-- Aplikasi Manajemen Usaha Bakpao: skema MVP, RLS per peran, dan pendukung sinkron.
-- Dibuat oleh scripts/gen_migration.py. Jalankan di proyek Supabase khusus bakpao.
--
-- Sinkron: perangkat mengirim antrean (upsert berdasarkan id) dan menarik baris dengan
-- server_updated_at > kursor terakhir. Ledger hanya ditambah; data master: updated_at terbaru menang.
-- Tidak ada foreign key: baris dari beberapa perangkat bisa tiba dalam urutan apa pun.

create table public.app_members (
  user_id uuid primary key,
  role text not null check (role in ('pemilik','penjual')),
  created_at timestamptz not null default now()
);
alter table public.app_members enable row level security;
revoke all on public.app_members from anon, authenticated;
grant select on public.app_members to authenticated;
create policy app_members_self on public.app_members for select to authenticated using (user_id = auth.uid());

create function public.member_role() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select role from public.app_members where user_id = auth.uid()
$$;
create function public.is_member() returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.app_members where user_id = auth.uid())
$$;
create function public.is_owner() returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.app_members where user_id = auth.uid() and role = 'pemilik')
$$;

-- Akun pertama yang menghubungkan perangkat menjadi pemilik. Akun lain harus didaftarkan pemilik.
create function public.claim_store() returns text
language plpgsql security definer set search_path = public, pg_temp as $$
declare r text;
begin
  if auth.uid() is null then raise exception 'Belum masuk'; end if;
  select role into r from public.app_members where user_id = auth.uid();
  if r is not null then return r; end if;
  perform pg_advisory_xact_lock(hashtext('bakpao_claim_store'));
  if exists (select 1 from public.app_members) then
    raise exception 'Akun ini belum terdaftar di toko. Minta pemilik menambahkannya.';
  end if;
  insert into public.app_members (user_id, role) values (auth.uid(), 'pemilik');
  return 'pemilik';
end $$;

-- Pemilik menambahkan akun lain (mis. akun khusus HP penjual) berdasarkan email.
create function public.add_member(p_email text, p_role text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid;
begin
  if not public.is_owner() then raise exception 'Hanya pemilik'; end if;
  if p_role not in ('pemilik','penjual') then raise exception 'Peran tidak dikenal'; end if;
  select id into uid from auth.users where lower(email) = lower(p_email);
  if uid is null then raise exception 'Akun dengan email itu belum ada di Supabase Auth'; end if;
  insert into public.app_members (user_id, role) values (uid, p_role)
  on conflict (user_id) do update set role = excluded.role;
end $$;

revoke execute on function public.member_role(), public.is_member(), public.is_owner(), public.claim_store(), public.add_member(text, text) from public, anon;
grant execute on function public.member_role(), public.is_member(), public.is_owner(), public.claim_store(), public.add_member(text, text) to authenticated;

-- Waktu server untuk kursor tarik.
create function public.touch_server_updated_at() returns trigger
language plpgsql set search_path = public, pg_temp as $$
begin
  new.server_updated_at := clock_timestamp();
  return new;
end $$;

-- Data master: yang terbaru menang. Perubahan yang lebih lama diabaikan (bukan error).
create function public.last_write_wins() returns trigger
language plpgsql set search_path = public, pg_temp as $$
begin
  if new.updated_at < old.updated_at then return null; end if;
  return new;
end $$;

-- Ledger: kolom tidak boleh diubah setelah tercatat.
create function public.ledger_append_only() returns trigger
language plpgsql set search_path = public, pg_temp as $$
begin
  raise exception 'Ledger % hanya boleh ditambah', tg_table_name;
end $$;

create table public.users (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  name text not null, role text not null check (role in ('pemilik','penjual')), pin_hash text not null, active boolean not null default true,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index users_server_updated_at_idx on public.users (server_updated_at);
create trigger users_touch before insert or update on public.users
  for each row execute function public.touch_server_updated_at();
create trigger users_lww before update on public.users
  for each row execute function public.last_write_wins();
alter table public.users enable row level security;
revoke all on public.users from anon, authenticated;
grant select, insert, update on public.users to authenticated;
create policy users_select on public.users for select to authenticated using (public.is_member());
create policy users_insert on public.users for insert to authenticated with check (public.is_owner());
create policy users_update on public.users for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.settings (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  store_name text not null default '', address text not null default '', phone text not null default '', overhead_per_batch numeric not null default 0,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index settings_server_updated_at_idx on public.settings (server_updated_at);
create trigger settings_touch before insert or update on public.settings
  for each row execute function public.touch_server_updated_at();
create trigger settings_lww before update on public.settings
  for each row execute function public.last_write_wins();
alter table public.settings enable row level security;
revoke all on public.settings from anon, authenticated;
grant select, insert, update on public.settings to authenticated;
create policy settings_select on public.settings for select to authenticated using (public.is_member());
create policy settings_insert on public.settings for insert to authenticated with check (public.is_owner());
create policy settings_update on public.settings for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.products (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  name text not null, active boolean not null default true,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index products_server_updated_at_idx on public.products (server_updated_at);
create trigger products_touch before insert or update on public.products
  for each row execute function public.touch_server_updated_at();
create trigger products_lww before update on public.products
  for each row execute function public.last_write_wins();
alter table public.products enable row level security;
revoke all on public.products from anon, authenticated;
grant select, insert, update on public.products to authenticated;
create policy products_select on public.products for select to authenticated using (public.is_member());
create policy products_insert on public.products for insert to authenticated with check (public.is_owner());
create policy products_update on public.products for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.variants (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  product_id uuid not null, name text not null, price bigint not null check (price >= 0), wholesale_price bigint not null check (wholesale_price >= 0), color text not null default '#d9cbb5', active boolean not null default true,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index variants_server_updated_at_idx on public.variants (server_updated_at);
create trigger variants_touch before insert or update on public.variants
  for each row execute function public.touch_server_updated_at();
create trigger variants_lww before update on public.variants
  for each row execute function public.last_write_wins();
alter table public.variants enable row level security;
revoke all on public.variants from anon, authenticated;
grant select, insert, update on public.variants to authenticated;
create policy variants_select on public.variants for select to authenticated using (public.is_member());
create policy variants_insert on public.variants for insert to authenticated with check (public.is_owner());
create policy variants_update on public.variants for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.ingredients (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  name text not null, unit text not null, min_stock numeric not null default 0, last_purchase_price numeric not null default 0, supplier_id uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index ingredients_server_updated_at_idx on public.ingredients (server_updated_at);
create trigger ingredients_touch before insert or update on public.ingredients
  for each row execute function public.touch_server_updated_at();
create trigger ingredients_lww before update on public.ingredients
  for each row execute function public.last_write_wins();
alter table public.ingredients enable row level security;
revoke all on public.ingredients from anon, authenticated;
grant select, insert, update on public.ingredients to authenticated;
create policy ingredients_select on public.ingredients for select to authenticated using (public.is_member());
create policy ingredients_insert on public.ingredients for insert to authenticated with check (public.is_owner());
create policy ingredients_update on public.ingredients for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.recipes (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  variant_id uuid not null, batch_yield integer not null check (batch_yield > 0),
  server_updated_at timestamptz not null default clock_timestamp()
);
create index recipes_server_updated_at_idx on public.recipes (server_updated_at);
create trigger recipes_touch before insert or update on public.recipes
  for each row execute function public.touch_server_updated_at();
create trigger recipes_lww before update on public.recipes
  for each row execute function public.last_write_wins();
alter table public.recipes enable row level security;
revoke all on public.recipes from anon, authenticated;
grant select, insert, update on public.recipes to authenticated;
create policy recipes_select on public.recipes for select to authenticated using (public.is_member());
create policy recipes_insert on public.recipes for insert to authenticated with check (public.is_owner());
create policy recipes_update on public.recipes for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.recipe_items (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  recipe_id uuid not null, ingredient_id uuid not null, qty_per_batch numeric not null check (qty_per_batch >= 0),
  server_updated_at timestamptz not null default clock_timestamp()
);
create index recipe_items_server_updated_at_idx on public.recipe_items (server_updated_at);
create index recipe_items_recipe_id_idx on public.recipe_items (recipe_id);
create trigger recipe_items_touch before insert or update on public.recipe_items
  for each row execute function public.touch_server_updated_at();
create trigger recipe_items_lww before update on public.recipe_items
  for each row execute function public.last_write_wins();
alter table public.recipe_items enable row level security;
revoke all on public.recipe_items from anon, authenticated;
grant select, insert, update on public.recipe_items to authenticated;
create policy recipe_items_select on public.recipe_items for select to authenticated using (public.is_member());
create policy recipe_items_insert on public.recipe_items for insert to authenticated with check (public.is_owner());
create policy recipe_items_update on public.recipe_items for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.production_plans (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  plan_date date not null, variant_id uuid not null, planned_qty integer not null check (planned_qty >= 0), created_by uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index production_plans_server_updated_at_idx on public.production_plans (server_updated_at);
create trigger production_plans_touch before insert or update on public.production_plans
  for each row execute function public.touch_server_updated_at();
create trigger production_plans_lww before update on public.production_plans
  for each row execute function public.last_write_wins();
alter table public.production_plans enable row level security;
revoke all on public.production_plans from anon, authenticated;
grant select, insert, update on public.production_plans to authenticated;
create policy production_plans_select on public.production_plans for select to authenticated using (public.is_member());
create policy production_plans_insert on public.production_plans for insert to authenticated with check (public.is_owner());
create policy production_plans_update on public.production_plans for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.productions (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  production_date date not null, variant_id uuid not null, batches integer not null check (batches >= 0), produced_qty integer not null check (produced_qty >= 0), failed_qty integer not null default 0 check (failed_qty >= 0), created_by uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index productions_server_updated_at_idx on public.productions (server_updated_at);
create trigger productions_touch before insert or update on public.productions
  for each row execute function public.touch_server_updated_at();
create trigger productions_append_only before update or delete on public.productions
  for each row execute function public.ledger_append_only();
alter table public.productions enable row level security;
revoke all on public.productions from anon, authenticated;
grant select, insert on public.productions to authenticated;
create policy productions_select on public.productions for select to authenticated using (public.is_member());
create policy productions_insert on public.productions for insert to authenticated with check (public.is_owner());

create table public.ingredient_movements (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  ingredient_id uuid not null, qty numeric not null, reason text not null check (reason in ('pembelian','produksi','opname','koreksi')), ref_id uuid, occurred_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index ingredient_movements_server_updated_at_idx on public.ingredient_movements (server_updated_at);
create index ingredient_movements_ingredient_id_idx on public.ingredient_movements (ingredient_id);
create trigger ingredient_movements_touch before insert or update on public.ingredient_movements
  for each row execute function public.touch_server_updated_at();
create trigger ingredient_movements_append_only before update or delete on public.ingredient_movements
  for each row execute function public.ledger_append_only();
alter table public.ingredient_movements enable row level security;
revoke all on public.ingredient_movements from anon, authenticated;
grant select, insert on public.ingredient_movements to authenticated;
create policy ingredient_movements_select on public.ingredient_movements for select to authenticated using (public.is_member());
create policy ingredient_movements_insert on public.ingredient_movements for insert to authenticated with check (public.is_owner());

create table public.variant_movements (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  variant_id uuid not null, qty integer not null, reason text not null check (reason in ('produksi','jual','pesanan_diambil','titip_keluar','titip_kembali','buang','batal_jual','koreksi')), ref_id uuid, occurred_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index variant_movements_server_updated_at_idx on public.variant_movements (server_updated_at);
create index variant_movements_variant_id_idx on public.variant_movements (variant_id);
create trigger variant_movements_touch before insert or update on public.variant_movements
  for each row execute function public.touch_server_updated_at();
create trigger variant_movements_append_only before update or delete on public.variant_movements
  for each row execute function public.ledger_append_only();
alter table public.variant_movements enable row level security;
revoke all on public.variant_movements from anon, authenticated;
grant select, insert on public.variant_movements to authenticated;
create policy variant_movements_select on public.variant_movements for select to authenticated using (public.is_member());
create policy variant_movements_insert on public.variant_movements for insert to authenticated with check (public.is_member());

create table public.suppliers (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  name text not null, phone text not null default '',
  server_updated_at timestamptz not null default clock_timestamp()
);
create index suppliers_server_updated_at_idx on public.suppliers (server_updated_at);
create trigger suppliers_touch before insert or update on public.suppliers
  for each row execute function public.touch_server_updated_at();
create trigger suppliers_lww before update on public.suppliers
  for each row execute function public.last_write_wins();
alter table public.suppliers enable row level security;
revoke all on public.suppliers from anon, authenticated;
grant select, insert, update on public.suppliers to authenticated;
create policy suppliers_select on public.suppliers for select to authenticated using (public.is_member());
create policy suppliers_insert on public.suppliers for insert to authenticated with check (public.is_owner());
create policy suppliers_update on public.suppliers for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.purchases (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  purchase_date date not null, supplier_id uuid, total bigint not null default 0, created_by uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index purchases_server_updated_at_idx on public.purchases (server_updated_at);
create trigger purchases_touch before insert or update on public.purchases
  for each row execute function public.touch_server_updated_at();
create trigger purchases_append_only before update or delete on public.purchases
  for each row execute function public.ledger_append_only();
alter table public.purchases enable row level security;
revoke all on public.purchases from anon, authenticated;
grant select, insert on public.purchases to authenticated;
create policy purchases_select on public.purchases for select to authenticated using (public.is_member());
create policy purchases_insert on public.purchases for insert to authenticated with check (public.is_owner());

create table public.purchase_items (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  purchase_id uuid not null, ingredient_id uuid not null, qty numeric not null check (qty > 0), unit_price numeric not null default 0,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index purchase_items_server_updated_at_idx on public.purchase_items (server_updated_at);
create index purchase_items_purchase_id_idx on public.purchase_items (purchase_id);
create trigger purchase_items_touch before insert or update on public.purchase_items
  for each row execute function public.touch_server_updated_at();
create trigger purchase_items_append_only before update or delete on public.purchase_items
  for each row execute function public.ledger_append_only();
alter table public.purchase_items enable row level security;
revoke all on public.purchase_items from anon, authenticated;
grant select, insert on public.purchase_items to authenticated;
create policy purchase_items_select on public.purchase_items for select to authenticated using (public.is_member());
create policy purchase_items_insert on public.purchase_items for insert to authenticated with check (public.is_owner());

create table public.stock_opnames (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  opname_date date not null, ingredient_id uuid not null, system_qty numeric not null, physical_qty numeric not null, difference numeric not null, created_by uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index stock_opnames_server_updated_at_idx on public.stock_opnames (server_updated_at);
create trigger stock_opnames_touch before insert or update on public.stock_opnames
  for each row execute function public.touch_server_updated_at();
create trigger stock_opnames_append_only before update or delete on public.stock_opnames
  for each row execute function public.ledger_append_only();
alter table public.stock_opnames enable row level security;
revoke all on public.stock_opnames from anon, authenticated;
grant select, insert on public.stock_opnames to authenticated;
create policy stock_opnames_select on public.stock_opnames for select to authenticated using (public.is_member());
create policy stock_opnames_insert on public.stock_opnames for insert to authenticated with check (public.is_owner());

create table public.customers (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  name text not null, phone text not null default '', is_wholesale boolean not null default false, is_member boolean not null default false, points integer not null default 0,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index customers_server_updated_at_idx on public.customers (server_updated_at);
create trigger customers_touch before insert or update on public.customers
  for each row execute function public.touch_server_updated_at();
create trigger customers_lww before update on public.customers
  for each row execute function public.last_write_wins();
alter table public.customers enable row level security;
revoke all on public.customers from anon, authenticated;
grant select, insert, update on public.customers to authenticated;
create policy customers_select on public.customers for select to authenticated using (public.is_member());
create policy customers_insert on public.customers for insert to authenticated with check (public.is_member());
create policy customers_update on public.customers for update to authenticated using (public.is_member()) with check (public.is_member());

create table public.transactions (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  transaction_no text not null unique, customer_id uuid, cashier_id uuid not null, subtotal bigint not null, discount bigint not null default 0, total bigint not null check (total >= 0), status text not null check (status in ('selesai','dibatalkan')), cancelled_by uuid, cancel_reason text, transaction_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index transactions_server_updated_at_idx on public.transactions (server_updated_at);
create index transactions_transaction_at_idx on public.transactions (transaction_at);
create trigger transactions_touch before insert or update on public.transactions
  for each row execute function public.touch_server_updated_at();
create trigger transactions_lww before update on public.transactions
  for each row execute function public.last_write_wins();
alter table public.transactions enable row level security;
revoke all on public.transactions from anon, authenticated;
grant select, insert, update on public.transactions to authenticated;
create policy transactions_select on public.transactions for select to authenticated using (public.is_member());
create policy transactions_insert on public.transactions for insert to authenticated with check (public.is_member());
create policy transactions_update on public.transactions for update to authenticated using (public.is_member()) with check (public.is_member());

create table public.transaction_items (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  transaction_id uuid not null, variant_id uuid not null, qty integer not null check (qty > 0), unit_price bigint not null, discount bigint not null default 0, note text,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index transaction_items_server_updated_at_idx on public.transaction_items (server_updated_at);
create index transaction_items_transaction_id_idx on public.transaction_items (transaction_id);
create trigger transaction_items_touch before insert or update on public.transaction_items
  for each row execute function public.touch_server_updated_at();
create trigger transaction_items_append_only before update or delete on public.transaction_items
  for each row execute function public.ledger_append_only();
alter table public.transaction_items enable row level security;
revoke all on public.transaction_items from anon, authenticated;
grant select, insert on public.transaction_items to authenticated;
create policy transaction_items_select on public.transaction_items for select to authenticated using (public.is_member());
create policy transaction_items_insert on public.transaction_items for insert to authenticated with check (public.is_member());

create table public.transaction_payments (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  transaction_id uuid not null, method text not null check (method in ('tunai','qris','transfer')), amount bigint not null, cash_received bigint,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index transaction_payments_server_updated_at_idx on public.transaction_payments (server_updated_at);
create index transaction_payments_transaction_id_idx on public.transaction_payments (transaction_id);
create trigger transaction_payments_touch before insert or update on public.transaction_payments
  for each row execute function public.touch_server_updated_at();
create trigger transaction_payments_append_only before update or delete on public.transaction_payments
  for each row execute function public.ledger_append_only();
alter table public.transaction_payments enable row level security;
revoke all on public.transaction_payments from anon, authenticated;
grant select, insert on public.transaction_payments to authenticated;
create policy transaction_payments_select on public.transaction_payments for select to authenticated using (public.is_member());
create policy transaction_payments_insert on public.transaction_payments for insert to authenticated with check (public.is_member());

create table public.orders (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  order_no text not null unique, customer_id uuid not null, pickup_at timestamptz not null, status text not null check (status in ('dipesan','diproduksi','siap','diambil','batal')), total bigint not null, created_by uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index orders_server_updated_at_idx on public.orders (server_updated_at);
create trigger orders_touch before insert or update on public.orders
  for each row execute function public.touch_server_updated_at();
create trigger orders_lww before update on public.orders
  for each row execute function public.last_write_wins();
alter table public.orders enable row level security;
revoke all on public.orders from anon, authenticated;
grant select, insert, update on public.orders to authenticated;
create policy orders_select on public.orders for select to authenticated using (public.is_member());
create policy orders_insert on public.orders for insert to authenticated with check (public.is_member());
create policy orders_update on public.orders for update to authenticated using (public.is_member()) with check (public.is_member());

create table public.order_items (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  order_id uuid not null, variant_id uuid not null, qty integer not null check (qty > 0), unit_price bigint not null,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index order_items_server_updated_at_idx on public.order_items (server_updated_at);
create index order_items_order_id_idx on public.order_items (order_id);
create trigger order_items_touch before insert or update on public.order_items
  for each row execute function public.touch_server_updated_at();
create trigger order_items_lww before update on public.order_items
  for each row execute function public.last_write_wins();
alter table public.order_items enable row level security;
revoke all on public.order_items from anon, authenticated;
grant select, insert, update on public.order_items to authenticated;
create policy order_items_select on public.order_items for select to authenticated using (public.is_member());
create policy order_items_insert on public.order_items for insert to authenticated with check (public.is_member());
create policy order_items_update on public.order_items for update to authenticated using (public.is_member()) with check (public.is_member());

create table public.order_payments (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  order_id uuid not null, method text not null check (method in ('tunai','qris','transfer')), amount bigint not null check (amount > 0), paid_at timestamptz not null,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index order_payments_server_updated_at_idx on public.order_payments (server_updated_at);
create index order_payments_order_id_idx on public.order_payments (order_id);
create trigger order_payments_touch before insert or update on public.order_payments
  for each row execute function public.touch_server_updated_at();
create trigger order_payments_append_only before update or delete on public.order_payments
  for each row execute function public.ledger_append_only();
alter table public.order_payments enable row level security;
revoke all on public.order_payments from anon, authenticated;
grant select, insert on public.order_payments to authenticated;
create policy order_payments_select on public.order_payments for select to authenticated using (public.is_member());
create policy order_payments_insert on public.order_payments for insert to authenticated with check (public.is_member());

create table public.consignments (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  outlet_name text not null, variant_id uuid not null, qty integer not null check (qty > 0), sold_qty integer not null default 0, returned_qty integer not null default 0, sent_at timestamptz not null, settled_at timestamptz,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index consignments_server_updated_at_idx on public.consignments (server_updated_at);
create trigger consignments_touch before insert or update on public.consignments
  for each row execute function public.touch_server_updated_at();
create trigger consignments_lww before update on public.consignments
  for each row execute function public.last_write_wins();
alter table public.consignments enable row level security;
revoke all on public.consignments from anon, authenticated;
grant select, insert, update on public.consignments to authenticated;
create policy consignments_select on public.consignments for select to authenticated using (public.is_member());
create policy consignments_insert on public.consignments for insert to authenticated with check (public.is_member());
create policy consignments_update on public.consignments for update to authenticated using (public.is_member()) with check (public.is_member());

create table public.expenses (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  expense_date date not null, category text not null, amount bigint not null check (amount > 0), method text not null check (method in ('tunai','qris','transfer')), note text not null default '', created_by uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index expenses_server_updated_at_idx on public.expenses (server_updated_at);
create trigger expenses_touch before insert or update on public.expenses
  for each row execute function public.touch_server_updated_at();
create trigger expenses_lww before update on public.expenses
  for each row execute function public.last_write_wins();
alter table public.expenses enable row level security;
revoke all on public.expenses from anon, authenticated;
grant select, insert, update on public.expenses to authenticated;
create policy expenses_select on public.expenses for select to authenticated using (public.is_member());
create policy expenses_insert on public.expenses for insert to authenticated with check (public.is_owner());
create policy expenses_update on public.expenses for update to authenticated using (public.is_owner()) with check (public.is_owner());

create table public.cash_closings (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  closing_date date not null unique, opening_cash bigint not null, cash_in bigint not null, cash_expenses bigint not null, expected_cash bigint not null, actual_cash bigint not null, difference bigint not null, closed_by uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index cash_closings_server_updated_at_idx on public.cash_closings (server_updated_at);
create trigger cash_closings_touch before insert or update on public.cash_closings
  for each row execute function public.touch_server_updated_at();
create trigger cash_closings_lww before update on public.cash_closings
  for each row execute function public.last_write_wins();
alter table public.cash_closings enable row level security;
revoke all on public.cash_closings from anon, authenticated;
grant select, insert, update on public.cash_closings to authenticated;
create policy cash_closings_select on public.cash_closings for select to authenticated using (public.is_member());
create policy cash_closings_insert on public.cash_closings for insert to authenticated with check (public.is_member());
create policy cash_closings_update on public.cash_closings for update to authenticated using (public.is_member()) with check (public.is_member());

create table public.stock_closings (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  closing_date date not null, variant_id uuid not null, remaining_qty integer not null, discarded_qty integer not null default 0,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index stock_closings_server_updated_at_idx on public.stock_closings (server_updated_at);
create trigger stock_closings_touch before insert or update on public.stock_closings
  for each row execute function public.touch_server_updated_at();
create trigger stock_closings_append_only before update or delete on public.stock_closings
  for each row execute function public.ledger_append_only();
alter table public.stock_closings enable row level security;
revoke all on public.stock_closings from anon, authenticated;
grant select, insert on public.stock_closings to authenticated;
create policy stock_closings_select on public.stock_closings for select to authenticated using (public.is_member());
create policy stock_closings_insert on public.stock_closings for insert to authenticated with check (public.is_member());

create table public.point_ledger (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  customer_id uuid not null, points integer not null, reason text not null, ref_id uuid,
  server_updated_at timestamptz not null default clock_timestamp()
);
create index point_ledger_server_updated_at_idx on public.point_ledger (server_updated_at);
create index point_ledger_customer_id_idx on public.point_ledger (customer_id);
create trigger point_ledger_touch before insert or update on public.point_ledger
  for each row execute function public.touch_server_updated_at();
create trigger point_ledger_append_only before update or delete on public.point_ledger
  for each row execute function public.ledger_append_only();
alter table public.point_ledger enable row level security;
revoke all on public.point_ledger from anon, authenticated;
grant select, insert on public.point_ledger to authenticated;
create policy point_ledger_select on public.point_ledger for select to authenticated using (public.is_member());
create policy point_ledger_insert on public.point_ledger for insert to authenticated with check (public.is_member());

-- Hak akses khusus pada tabel yang boleh ditulis penjual.
-- Pembatalan transaksi hanya pemilik; status grosir pelanggan hanya diubah pemilik.
create function public.guard_seller_changes() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if public.is_owner() or auth.uid() is null then return new; end if;
  if tg_table_name = 'transactions' then
    if new.status <> 'selesai' and (tg_op = 'INSERT' or new.status is distinct from old.status) then
      raise exception 'Hanya pemilik yang bisa membatalkan transaksi';
    end if;
  elsif tg_table_name = 'customers' then
    if (tg_op = 'INSERT' and new.is_wholesale) or (tg_op = 'UPDATE' and new.is_wholesale is distinct from old.is_wholesale) then
      raise exception 'Hanya pemilik yang bisa mengubah status grosir';
    end if;
  end if;
  return new;
end $$;
create trigger transactions_guard before insert or update on public.transactions for each row execute function public.guard_seller_changes();
create trigger customers_guard before insert or update on public.customers for each row execute function public.guard_seller_changes();

-- Kode perangkat yang sudah dipakai (untuk memberi kode unik pada perangkat baru).
create function public.device_codes() returns table (device_id text, code text)
language sql stable security definer set search_path = public, pg_temp as $$
  select distinct t.device_id, split_part(t.transaction_no, '-', 1)
  from public.transactions t
  where public.is_member()
$$;
revoke execute on function public.device_codes() from public, anon;
grant execute on function public.device_codes() to authenticated;

