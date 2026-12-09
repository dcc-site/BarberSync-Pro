-- Multi-tenant, langkah 1: tabel tenants (lihat docs/fase-1-persiapan.md).
-- * Satu baris = satu bisnis barbershop yang berlangganan.
-- * Toko yang sudah ada menjadi tenant pertama (TNT-UTAMA, is_default = true).
--   Tenant default dipakai booking publik tanpa slug, agar link booking lama tetap jalan.
-- * Selama pilot, tenant baru dibuat manual oleh pengelola platform (service_role / SQL Editor).
-- * Belum ada tabel lain yang merujuk ke sini; perilaku aplikasi tidak berubah.

create table if not exists tenants (
  id text primary key,
  slug text not null unique
    check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(slug) between 3 and 40),
  name text not null check (btrim(name) <> ''),
  status text not null default 'active' check (status in ('active', 'suspended')),
  is_default boolean not null default false,
  created_at text not null default now_wib()
);
-- Paling banyak satu tenant default.
create unique index if not exists uq_tenants_default on tenants(is_default) where is_default;

alter table tenants enable row level security;
revoke all on tenants from anon, authenticated;
grant all on tenants to service_role;

-- Tenant pertama: toko yang sudah ada. Nama diambil dari Pengaturan Toko bila terisi.
insert into tenants(id, slug, name, is_default)
values (
  'TNT-UTAMA',
  'utama',
  coalesce(nullif(btrim((select value from shop_settings where key = 'shop_name')), ''), 'Toko Utama'),
  true
)
on conflict (id) do nothing;
