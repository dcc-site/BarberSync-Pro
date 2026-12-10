-- Kontak pengelola platform untuk halaman publik (landing page /mulai): nomor WhatsApp dari
-- platform_settings (kunci contact_wa), agar nomor tidak ditulis di kode situs dan bisa diganti
-- lewat SQL Editor tanpa memasang ulang situs. Hanya nomor kontak; tidak ada data toko.
create or replace function public_platform_contact() returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('wa', coalesce((select value from platform_settings where key = 'contact_wa'), ''))
$$;
alter function public_platform_contact() owner to barbersync_app;
revoke all on function public_platform_contact() from public;
grant execute on function public_platform_contact() to anon, authenticated, service_role;
