-- Pengumuman dari pengelola platform untuk semua toko (mis. jadwal pemeliharaan server).
-- Disimpan di platform_settings: announcement_text, announcement_level ('info' | 'warning'),
-- announcement_until (YYYY-MM-DD; kosong = tampil sampai dihapus).
-- * platform_set_announcement(payload): menyimpan/menghapus pengumuman. Hanya service_role,
--   dipanggil edge function platform-tenants (aksi set_announcement) yang memeriksa
--   platform_admins. Teks kosong = hapus pengumuman.
-- * public_announcement(): pengumuman yang masih berlaku (null bila tidak ada atau sudah
--   lewat tanggalnya). Boleh untuk semua akun dan halaman masuk; isinya bukan data toko.

create or replace function platform_set_announcement(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_text text := btrim(coalesce(payload->>'text', ''));
  v_level text := coalesce(nullif(btrim(coalesce(payload->>'level', '')), ''), 'info');
  v_until text := btrim(coalesce(payload->>'until', ''));
  v_date date;
begin
  if length(v_text) > 300 then raise exception 'Pengumuman paling panjang 300 karakter.'; end if;
  if v_level not in ('info', 'warning') then raise exception 'Jenis pengumuman tidak dikenal.'; end if;
  if v_text = '' then
    v_level := 'info'; v_until := '';
  elsif v_until <> '' then
    begin
      v_date := v_until::date;
    exception when others then
      raise exception 'Tanggal berakhir tidak valid.';
    end;
    if v_date < today_wib()::date then raise exception 'Tanggal berakhir sudah lewat.'; end if;
    v_until := to_char(v_date, 'YYYY-MM-DD');
  end if;
  insert into platform_settings(key, value) values
    ('announcement_text', v_text), ('announcement_level', v_level), ('announcement_until', v_until)
  on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('success', true, 'message',
    case when v_text = '' then 'Pengumuman dihapus.' else 'Pengumuman disimpan dan tampil di semua toko.' end);
end $$;
revoke all on function platform_set_announcement(jsonb) from public, anon, authenticated;
grant execute on function platform_set_announcement(jsonb) to service_role;

create or replace function public_announcement() returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select case
           when x.t <> '' and (nullif(x.u, '') is null or nullif(x.u, '')::date >= today_wib()::date)
           then jsonb_build_object('text', x.t, 'level', coalesce(nullif(x.l, ''), 'info'), 'until', nullif(x.u, ''))
         end
    from (select coalesce((select value from platform_settings where key = 'announcement_text'), '') t,
                 coalesce((select value from platform_settings where key = 'announcement_level'), '') l,
                 coalesce((select value from platform_settings where key = 'announcement_until'), '') u) x
$$;
alter function public_announcement() owner to barbersync_app;
revoke all on function public_announcement() from public;
grant execute on function public_announcement() to anon, authenticated, service_role;
