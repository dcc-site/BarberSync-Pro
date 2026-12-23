-- Tes pencegahan pelanggan ganda (nomor WhatsApp sama).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_x uuid := gen_random_uuid(); r jsonb; a text; b text; v text; c customers%rowtype;
begin
  insert into auth.users(id, email) values (u_o, 'cdo@t'), (u_x, 'cdx@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'cdo@t', 'owner', 'active');
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);

  a := save_customer('{"name":"Abil","phone":"0855-1111-2222","loyalty_points":70}')->>'id';
  -- 1. berbagai penulisan nomor yang sama ditolak
  foreach v in array array['085511112222', '6285511112222', '+62 855 1111 2222', '85511112222', '62085511112222'] loop
    begin
      perform save_customer(jsonb_build_object('name', 'Lain', 'phone', v));
      raise exception 'TES GAGAL 1: % seharusnya ditolak', v;
    exception when others then if sqlerrm not like '%sudah terdaftar atas nama Abil%' then raise; end if;
    end;
  end loop;
  -- 2. nama sama dengan nomor beda diterima
  b := save_customer('{"name":"Abil","phone":"085511113333"}')->>'id';
  if b is null or b = a then raise exception 'TES GAGAL 2'; end if;
  -- 3. edit: nomor sendiri boleh, nomor orang lain ditolak
  perform save_customer(jsonb_build_object('id', a, 'name', 'Abil S', 'phone', '+6285511112222'));
  begin
    perform save_customer(jsonb_build_object('id', b, 'name', 'Abil', 'phone', '085511112222'));
    raise exception 'TES GAGAL 3: seharusnya ditolak';
  exception when others then if sqlerrm not like '%sudah terdaftar atas nama Abil S%' then raise; end if;
  end;
  -- 4. nomor pengganti yang pendek tidak diperiksa
  perform save_customer('{"name":"Tamu 1","phone":"0"}');
  perform save_customer('{"name":"Tamu 2","phone":"0"}');
  perform save_customer('{"name":"Tamu 3","phone":"-"}');
  perform save_customer('{"name":"Tamu 4","phone":"-"}');
  -- 5. data ganda lama tetap bisa diedit bila nomornya tidak diganti
  insert into customers(id, name, phone) values ('CD-1', 'Ganda 1', '6285511114444'), ('CD-2', 'Ganda 2', '6285511114444');
  perform save_customer('{"id":"CD-2","name":"Ganda Dua","phone":"085511114444"}');
  if (select name from customers where id = 'CD-2') <> 'Ganda Dua' then raise exception 'TES GAGAL 5'; end if;
  -- 6. pelanggan terarsip dipulihkan, poin tetap
  update customers set archived_at = now_wib(), loyalty_points = 70 where id = a;
  r := save_customer('{"name":"Abil Baru","phone":"085511112222","loyalty_points":0}');
  select * into c from customers where id = a;
  if r->>'id' <> a or c.archived_at is not null or c.loyalty_points <> 70 or c.name <> 'Abil Baru' then
    raise exception 'TES GAGAL 6: % %', r, to_jsonb(c);
  end if;
  -- 7. toko lain boleh memakai nomor yang sama
  perform set_config('request.jwt.claims', '', true);
  perform platform_create_tenant(jsonb_build_object('slug', 'uji-ganda', 'name', 'Toko Lain', 'branch_name', 'Satu',
    'owner_id', u_x, 'owner_name', 'Owner X', 'owner_email', 'cdx@t'));
  perform set_config('request.jwt.claims', json_build_object('sub', u_x)::text, true);
  if save_customer('{"name":"Abil","phone":"085511112222"}')->>'id' is null then raise exception 'TES GAGAL 7'; end if;
  raise notice 'customer_duplicate_test: LULUS';
end $test$;
