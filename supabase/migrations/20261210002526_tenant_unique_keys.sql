-- Multi-tenant, langkah 4: kunci unik per tenant (lihat docs/fase-1-persiapan.md).
-- * shop_settings: primary key (key)  -> (tenant_id, key)
-- * permissions:   primary key (role) -> (tenant_id, role)
-- * transactions:  unique (invoice_no) -> unique (tenant_id, invoice_no)
-- Fungsi yang bergantung pada kunci lama diubah di migrasi yang sama:
-- * save_shop_settings: on conflict (key) -> on conflict (tenant_id, key).
-- * save_permissions: sebelumnya menghapus SELURUH tabel permissions sebelum menyimpan;
--   kini hanya menghapus baris tenant pemanggil.
-- * create_transaction: nomor urut invoice harian dihitung per tenant.
-- Untuk toko utama (satu-satunya tenant) hasil ketiga fungsi tidak berubah.
-- Migrasi berikutnya yang menulis shop_settings/permissions harus memakai kunci baru.

alter table shop_settings drop constraint shop_settings_pkey, add primary key (tenant_id, key);
alter table permissions drop constraint permissions_pkey, add primary key (tenant_id, role);
alter table transactions drop constraint transactions_invoice_no_key,
  add constraint transactions_tenant_invoice_key unique (tenant_id, invoice_no);

create or replace function save_shop_settings(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  insert into shop_settings(key, value)
  select k, coalesce(v, '') from jsonb_each_text(coalesce(payload, '{}'::jsonb)) as t(k, v)
  on conflict (tenant_id, key) do update set value = excluded.value;
  return jsonb_build_object('success', true, 'message', 'Pengaturan toko berhasil disimpan.');
end $$;

create or replace function save_permissions(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from permissions where tenant_id = current_tenant_id();
  insert into permissions(role, allowed_modules)
  select k, coalesce(v, '') from jsonb_each_text(coalesce(payload, '{}'::jsonb)) as t(k, v);
  perform log_activity('UPDATE_PERMISSIONS', 'Memperbarui hak akses modul peran');
  return jsonb_build_object('success', true, 'message', 'Hak akses modul berhasil disimpan.');
end $$;

-- create_transaction: tambal satu baris (fungsinya panjang dan sudah beberapa kali ditambal).
do $do$
declare
  d text := pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure);
  v_old text := $a$select count(*) into v_count from transactions where invoice_no like 'INV-' || v_today || '-%';$a$;
  v_new text := $a$select count(*) into v_count from transactions
   where tenant_id = coalesce(current_tenant_id(), default_tenant_id()) and invoice_no like 'INV-' || v_today || '-%';$a$;
begin
  if position(v_new in d) > 0 then return; end if;
  if (length(d) - length(replace(d, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'Anchor nomor invoice create_transaction tidak ditemukan / tidak unik';
  end if;
  execute replace(d, v_old, v_new);
end $do$;
