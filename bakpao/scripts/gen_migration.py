"""Membuat migrasi skema Supabase dari daftar tabel PRD.
Jalankan: python3 scripts/gen_migration.py > supabase/migrations/20261206055309_bakpao_schema.sql
"""
T = {
 'users': "name text not null, role text not null check (role in ('pemilik','penjual')), pin_hash text not null, active boolean not null default true",
 'settings': "store_name text not null default '', address text not null default '', phone text not null default '', overhead_per_batch numeric not null default 0",
 'products': "name text not null, active boolean not null default true",
 'variants': "product_id uuid not null, name text not null, price bigint not null check (price >= 0), wholesale_price bigint not null check (wholesale_price >= 0), color text not null default '#d9cbb5', active boolean not null default true",
 'ingredients': "name text not null, unit text not null, min_stock numeric not null default 0, last_purchase_price numeric not null default 0, supplier_id uuid",
 'recipes': "variant_id uuid not null, batch_yield integer not null check (batch_yield > 0)",
 'recipe_items': "recipe_id uuid not null, ingredient_id uuid not null, qty_per_batch numeric not null check (qty_per_batch >= 0)",
 'production_plans': "plan_date date not null, variant_id uuid not null, planned_qty integer not null check (planned_qty >= 0), created_by uuid",
 'productions': "production_date date not null, variant_id uuid not null, batches integer not null check (batches >= 0), produced_qty integer not null check (produced_qty >= 0), failed_qty integer not null default 0 check (failed_qty >= 0), created_by uuid",
 'ingredient_movements': "ingredient_id uuid not null, qty numeric not null, reason text not null check (reason in ('pembelian','produksi','opname','koreksi')), ref_id uuid, occurred_at timestamptz not null",
 'variant_movements': "variant_id uuid not null, qty integer not null, reason text not null check (reason in ('produksi','jual','pesanan_diambil','titip_keluar','titip_kembali','buang','batal_jual','koreksi')), ref_id uuid, occurred_at timestamptz not null",
 'suppliers': "name text not null, phone text not null default ''",
 'purchases': "purchase_date date not null, supplier_id uuid, total bigint not null default 0, created_by uuid",
 'purchase_items': "purchase_id uuid not null, ingredient_id uuid not null, qty numeric not null check (qty > 0), unit_price numeric not null default 0",
 'stock_opnames': "opname_date date not null, ingredient_id uuid not null, system_qty numeric not null, physical_qty numeric not null, difference numeric not null, created_by uuid",
 'customers': "name text not null, phone text not null default '', is_wholesale boolean not null default false, is_member boolean not null default false, points integer not null default 0",
 'transactions': "transaction_no text not null unique, customer_id uuid, cashier_id uuid not null, subtotal bigint not null, discount bigint not null default 0, total bigint not null check (total >= 0), status text not null check (status in ('selesai','dibatalkan')), cancelled_by uuid, cancel_reason text, transaction_at timestamptz not null",
 'transaction_items': "transaction_id uuid not null, variant_id uuid not null, qty integer not null check (qty > 0), unit_price bigint not null, discount bigint not null default 0, note text",
 'transaction_payments': "transaction_id uuid not null, method text not null check (method in ('tunai','qris','transfer')), amount bigint not null, cash_received bigint",
 'orders': "order_no text not null unique, customer_id uuid not null, pickup_at timestamptz not null, status text not null check (status in ('dipesan','diproduksi','siap','diambil','batal')), total bigint not null, created_by uuid",
 'order_items': "order_id uuid not null, variant_id uuid not null, qty integer not null check (qty > 0), unit_price bigint not null",
 'order_payments': "order_id uuid not null, method text not null check (method in ('tunai','qris','transfer')), amount bigint not null check (amount > 0), paid_at timestamptz not null",
 'consignments': "outlet_name text not null, variant_id uuid not null, qty integer not null check (qty > 0), sold_qty integer not null default 0, returned_qty integer not null default 0, sent_at timestamptz not null, settled_at timestamptz",
 'expenses': "expense_date date not null, category text not null, amount bigint not null check (amount > 0), method text not null check (method in ('tunai','qris','transfer')), note text not null default '', created_by uuid",
 'cash_closings': "closing_date date not null unique, opening_cash bigint not null, cash_in bigint not null, cash_expenses bigint not null, expected_cash bigint not null, actual_cash bigint not null, difference bigint not null, closed_by uuid",
 'stock_closings': "closing_date date not null, variant_id uuid not null, remaining_qty integer not null, discarded_qty integer not null default 0",
 'point_ledger': "customer_id uuid not null, points integer not null, reason text not null, ref_id uuid",
}
INDEX = {
 'variant_movements': ['variant_id'], 'ingredient_movements': ['ingredient_id'], 'transactions': ['transaction_at'],
 'transaction_items': ['transaction_id'], 'transaction_payments': ['transaction_id'], 'order_items': ['order_id'],
 'order_payments': ['order_id'], 'recipe_items': ['recipe_id'], 'point_ledger': ['customer_id'], 'purchase_items': ['purchase_id'],
}
# Ledger: hanya ditambah, tidak pernah ditimpa (harus sama dengan LEDGER_TABLES di src/db.ts).
LEDGER = ['ingredient_movements','variant_movements','transaction_items','transaction_payments','order_payments','point_ledger',
          'purchase_items','stock_opnames','productions','stock_closings','purchases']
# Hanya pemilik yang boleh menulis (hak akses PRD).
OWNER_ONLY = ['users','settings','products','variants','ingredients','recipes','recipe_items','production_plans','productions',
              'ingredient_movements','suppliers','purchases','purchase_items','stock_opnames','expenses']

out = []
w = out.append
w("""-- Aplikasi Manajemen Usaha Bakpao: skema MVP, RLS per peran, dan pendukung sinkron.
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
""")

for t, cols in T.items():
    w(f"""create table public.{t} (
  id uuid primary key,
  device_id text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  {cols},
  server_updated_at timestamptz not null default clock_timestamp()
);
create index {t}_server_updated_at_idx on public.{t} (server_updated_at);""")
    for c in INDEX.get(t, []):
        w(f"create index {t}_{c}_idx on public.{t} ({c});")
    w(f"""create trigger {t}_touch before insert or update on public.{t}
  for each row execute function public.touch_server_updated_at();""")
    if t in LEDGER:
        w(f"""create trigger {t}_append_only before update or delete on public.{t}
  for each row execute function public.ledger_append_only();""")
    else:
        w(f"""create trigger {t}_lww before update on public.{t}
  for each row execute function public.last_write_wins();""")
    write_check = 'public.is_owner()' if t in OWNER_ONLY else 'public.is_member()'
    w(f"""alter table public.{t} enable row level security;
revoke all on public.{t} from anon, authenticated;
grant select, insert{'' if t in LEDGER else ', update'} on public.{t} to authenticated;
create policy {t}_select on public.{t} for select to authenticated using (public.is_member());
create policy {t}_insert on public.{t} for insert to authenticated with check ({write_check});""")
    if t not in LEDGER:
        w(f"create policy {t}_update on public.{t} for update to authenticated using ({write_check}) with check ({write_check});")
    w("")

w("""-- Hak akses khusus pada tabel yang boleh ditulis penjual.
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
""")
print("\n".join(out))
