-- Tes desain kartu member per toko.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_x uuid := gen_random_uuid(); r jsonb; x jsonb; id1 text; d jsonb;
  ok jsonb := '{"color":"#8b1e2d","title":"VIP MEMBER","note":"IG @toko","text":"light","shade":"60"}';
  img text := 'data:image/jpeg;base64,/9j/4AAQSkZJRg==';
begin
  insert into auth.users(id, email) values (u_o, 'kco@t'), (u_b, 'kcb@t'), (u_x, 'kcx@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'kco@t', 'owner', 'active'), (u_b, 'Barber', 'kcb@t', 'barber', 'active');
  perform platform_create_tenant(jsonb_build_object('slug', 'uji-kartu', 'name', 'Toko Lain', 'branch_name', 'Satu',
    'owner_id', u_x, 'owner_name', 'Owner X', 'owner_email', 'kcx@t'));

  -- 1. hanya Owner; masukan salah ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  begin perform save_member_card(ok); raise exception 'TES GAGAL 1: barber diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  foreach x in array array['{"color":"red"}','{"title":"1234567890123456789012345"}','{"text":"x"}','{"shade":"99"}']::jsonb[] loop
    begin perform save_member_card(ok || x); raise exception 'TES GAGAL 1: % diterima', x;
    exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  end loop;
  foreach x in array array['"https://a.b/c.jpg"','"data:image/svg+xml;base64,AAAA"','"data:image/jpeg;base64,AA\"onerror"']::jsonb[] loop
    begin perform save_member_card(ok, x #>> '{}'); raise exception 'TES GAGAL 1: % diterima', x;
    exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  end loop;
  begin perform save_member_card(ok, 'data:image/jpeg;base64,' || repeat('A', 400000)); raise exception 'TES GAGAL 1: kebesaran';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;

  -- 2. simpan; ubah tulisan tanpa mengirim gambar tidak menghapus gambarnya
  r := save_member_card(ok, img); id1 := r->'config'->>'bg_id';
  if coalesce(id1, '') = '' or r->'config'->>'color' <> '#8B1E2D' then raise exception 'TES GAGAL 2: %', r; end if;
  r := save_member_card(ok || '{"title":"MEMBER"}');
  if r->'config'->>'bg_id' <> id1 or member_card_bg() <> img then raise exception 'TES GAGAL 2: gambar hilang'; end if;

  -- 3. gambar tidak ikut data aplikasi, konfigurasinya ikut; barber bisa mengambil gambar
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  d := get_all_app_data()::jsonb->'settings';
  if d ? 'member_card_bg' or (d->>'member_card')::jsonb->>'title' <> 'MEMBER' then raise exception 'TES GAGAL 3'; end if;
  if member_card_bg() <> img then raise exception 'TES GAGAL 3: barber'; end if;

  -- 4. toko lain tidak melihatnya
  perform set_config('request.jwt.claims', json_build_object('sub', u_x)::text, true);
  if member_card_bg() <> '' then raise exception 'TES GAGAL 4'; end if;

  -- 5. hapus gambar
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  r := save_member_card(ok, '');
  if r->'config'->>'bg_id' <> '' or member_card_bg() <> '' then raise exception 'TES GAGAL 5'; end if;
  raise notice 'Tes desain kartu member: SEMUA LULUS';
end $test$;
