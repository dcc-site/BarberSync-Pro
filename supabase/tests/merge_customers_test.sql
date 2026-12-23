-- Tes penggabungan pelanggan ganda.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_x uuid := gen_random_uuid(); r jsonb; c customers%rowtype;
  p0 numeric; ids text[];
begin
  insert into auth.users(id, email) values (u_o, 'mgo@t'), (u_b, 'mgb@t'), (u_x, 'mgx@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'mgo@t', 'owner', 'active'), (u_b, 'Barber', 'mgb@t', 'barber', 'active');
  insert into barbers(id, name) values ('MG-B', 'Barber MG');
  insert into services(id, name, price, duration_minutes) values ('MG-S', 'Potong MG', 50000, 30);
  insert into customers(id, name, phone, loyalty_points, total_visits, hair_notes, favorite_barber_id, created_at) values
    ('MG-1', 'Abil',   '6285522220001', 100, 9, 'Mid fade', '',     '2026-01-01'),
    ('MG-2', 'Abil A', '085522220001',  800, 2, '',         '',     '2026-02-01'),
    ('MG-3', 'abil',   '85522220001',    50, 1, 'Mid fade', 'MG-B', '2026-03-01'),
    ('MG-4', 'Lain',   '6285522220009',  10, 1, '',         '',     '2026-01-01'),
    ('MG-5', 'T1', '0', 0, 0, '', '', '2026-01-01'), ('MG-6', 'T2', '0', 0, 0, '', '', '2026-01-01');
  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total, payment_method, cash_received, change_amount, status, created_at)
    values ('MG-T', 'MG-INV', 'MG-1', u_o, 50000, 0, 50000, 'Tunai', 50000, 0, 'paid', now_wib());
  insert into appointments(id, type, queue_number, customer_id, barber_id, service_id, appointment_date, appointment_time, status)
    values ('MG-A', 'booking', 'B-901', 'MG-3', 'MG-B', 'MG-S', current_date + 1, '10:00', 'done');
  select price into p0 from appointments where id = 'MG-A';

  -- 1. barber ditolak; nomor beda, nomor pendek, kurang dari 2, dan id tak dikenal ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  begin perform merge_customers(array['MG-1','MG-2']); raise exception 'TES GAGAL 1';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  foreach r in array array['["MG-1","MG-4"]','["MG-5","MG-6"]','["MG-1","MG-1"]','["MG-1","MG-X"]']::jsonb[] loop
    select array_agg(x) into ids from jsonb_array_elements_text(r) x;
    begin perform merge_customers(ids); raise exception 'TES GAGAL 1: % diterima', r;
    exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  end loop;

  -- 2. poin terbanyak dipertahankan walau kunjungannya lebih sedikit; semua dijumlahkan
  r := merge_customers(array['MG-1','MG-2','MG-3']);
  select * into c from customers where id = 'MG-2';
  if r->>'id' <> 'MG-2' or c.loyalty_points <> 950 or c.total_visits <> 12 or c.hair_notes <> 'Mid fade'
     or c.favorite_barber_id <> 'MG-B' or c.archived_at is not null or c.name <> 'Abil A' then
    raise exception 'TES GAGAL 2: % %', r, to_jsonb(c);
  end if;
  if exists (select 1 from customers where id in ('MG-1','MG-3') and (archived_at is null or loyalty_points <> 0 or total_visits <> 0)) then
    raise exception 'TES GAGAL 2: data lama tidak diarsipkan';
  end if;
  -- 3. riwayat pindah tanpa mengubah harga booking; tercatat di log
  if (select customer_id from transactions where id = 'MG-T') <> 'MG-2' or (select customer_id from appointments where id = 'MG-A') <> 'MG-2'
     or (select price from appointments where id = 'MG-A') is distinct from p0 then raise exception 'TES GAGAL 3'; end if;
  if not exists (select 1 from activity_logs where action = 'MERGE_CUSTOMERS' and details like '%MG-1%100 poin%') then raise exception 'TES GAGAL 3: log'; end if;
  -- 4. tidak bisa diulang
  begin perform merge_customers(array['MG-1','MG-2']); raise exception 'TES GAGAL 4';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  -- 5. nomor itu tetap dianggap milik data yang dipertahankan
  begin perform save_customer('{"name":"Z","phone":"085522220001"}'); raise exception 'TES GAGAL 5';
  exception when others then if sqlerrm not like '%atas nama Abil A%' then raise; end if; end;
  -- 6. toko lain tidak bisa menyentuhnya
  insert into customers(id, name, phone) values ('MG-7', 'Kembar', '6285522220001');
  perform set_config('request.jwt.claims', '', true);
  perform platform_create_tenant(jsonb_build_object('slug', 'uji-gabung', 'name', 'Toko Lain', 'branch_name', 'Satu',
    'owner_id', u_x, 'owner_name', 'Owner X', 'owner_email', 'mgx@t'));
  perform set_config('request.jwt.claims', json_build_object('sub', u_x)::text, true);
  begin perform merge_customers(array['MG-2','MG-7']); raise exception 'TES GAGAL 6';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  raise notice 'Tes gabungkan pelanggan: SEMUA LULUS';
end $test$;
