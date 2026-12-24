-- Desain kartu member per toko: warna, tulisan, dan gambar latar (Pengaturan Toko, khusus Owner).
-- * shop_settings 'member_card' = JSON {color, title, note, text, shade, bg_id}; ikut get_all_app_data.
-- * shop_settings 'member_card_bg' = gambar latar (data URL JPEG). Besar, jadi TIDAK ikut get_all_app_data;
--   diambil lewat member_card_bg() hanya saat kartu dibuka. bg_id berubah setiap gambar diganti.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;
select pg_temp.tambal(p.oid::regprocedure::text, 'from shop_settings ss)', $b$from shop_settings ss where ss.key <> 'member_card_bg')$b$)
  from pg_proc p where p.proname = 'get_all_app_data' and p.pronamespace = 'public'::regnamespace;

create function member_card_bg() returns text
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform app_assert_view(array['owner','manager','admin','barber']);
  return coalesce((select value from shop_settings where key = 'member_card_bg'), '');
end $$;
alter function member_card_bg() owner to barbersync_app;
revoke all on function member_card_bg() from public, anon;
grant execute on function member_card_bg() to authenticated;

-- p_bg: null = gambar latar tidak diubah, '' = dihapus
create function save_member_card(p_config jsonb, p_bg text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_color text := upper(coalesce(p_config->>'color', '')); v_title text := trim(coalesce(p_config->>'title', ''));
  v_note text := trim(coalesce(p_config->>'note', '')); v_text text := coalesce(p_config->>'text', 'auto');
  v_shade text := coalesce(p_config->>'shade', '35'); v_bg_id text; v_cfg jsonb;
begin
  perform app_assert(array['owner']);
  if v_color !~ '^#[0-9A-F]{6}$' then raise exception 'Warna kartu tidak valid.'; end if;
  if length(v_title) > 24 then raise exception 'Judul kartu maksimal 24 huruf.'; end if;
  if length(v_note) > 60 then raise exception 'Tulisan bawah maksimal 60 huruf.'; end if;
  if v_text not in ('auto', 'light', 'dark') or v_shade not in ('0', '35', '60') then raise exception 'Pengaturan kartu tidak valid.'; end if;
  if p_bg <> '' and (length(p_bg) > 400000 or p_bg !~ '^data:image/jpeg;base64,[A-Za-z0-9+/]+=*$') then
    raise exception 'Gambar latar tidak valid atau terlalu besar.';
  end if;

  if p_bg is null then
    v_bg_id := coalesce((select value::jsonb->>'bg_id' from shop_settings where key = 'member_card' and value <> ''), '');
  elsif p_bg = '' then
    delete from shop_settings where key = 'member_card_bg';
    v_bg_id := '';
  else
    insert into shop_settings(key, value) values ('member_card_bg', p_bg)
    on conflict (tenant_id, key) do update set value = excluded.value;
    v_bg_id := md5(p_bg);
  end if;
  v_cfg := jsonb_build_object('color', v_color, 'title', v_title, 'note', v_note, 'text', v_text, 'shade', v_shade, 'bg_id', v_bg_id);
  insert into shop_settings(key, value) values ('member_card', v_cfg::text)
  on conflict (tenant_id, key) do update set value = excluded.value;
  perform log_activity('MEMBER_CARD_DESIGN', 'Mengubah desain kartu member');
  return jsonb_build_object('success', true, 'config', v_cfg, 'message', 'Desain kartu member disimpan.');
end $$;
alter function save_member_card(jsonb, text) owner to barbersync_app;
revoke all on function save_member_card(jsonb, text) from public, anon;
grant execute on function save_member_card(jsonb, text) to authenticated;
