-- Tes poin loyalitas tercatat di transaksi (untuk struk): didapat, ditukar, sisa poin.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_k uuid := gen_random_uuid();
  r jsonb; t transactions%rowtype;
begin
  insert into auth.users(id, email) values (u_k, 'pk@t');
  insert into profiles(id, name, email, role, status) values (u_k, 'Kasir', 'pk@t', 'admin', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role) values
    ('PT-K', u_k, 'Kasir', 'percent', 40, 'available', 'barber');
  insert into customers(id, name, phone, loyalty_points) values ('PT-C', 'Pelanggan Poin', '081277770001', 30);
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform shift_open('{"opening_cash":0}');

  -- 1. pelanggan terdaftar: 65.000 -> +60 poin (bawaan 10 poin per 10.000), tukar Rp5.000 = 5 poin
  r := create_transaction('{"customer_id":"PT-C","payment_method":"QRIS","discount_total":5000,"redeem_points_rp":5000,
    "items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"PT-K","qty":1,"unit_price":65000}]}');
  select * into t from transactions where id = r->'transaction'->>'id';
  if t.points_earned <> 60 or t.points_redeemed <> 5 or t.points_balance <> 85 then
    raise exception 'TES GAGAL 1: poin % / % / %', t.points_earned, t.points_redeemed, t.points_balance;
  end if;
  if (r->'transaction'->>'points_balance')::numeric <> 85 or (select loyalty_points from customers where id = 'PT-C') <> 85 then
    raise exception 'TES GAGAL 1: hasil % / saldo pelanggan', r->'transaction';
  end if;

  -- 2. tanpa pelanggan: kolom poin kosong
  r := create_transaction('{"payment_method":"QRIS",
    "items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"PT-K","qty":1,"unit_price":65000}]}');
  select * into t from transactions where id = r->'transaction'->>'id';
  if t.points_earned is not null or t.points_balance is not null then raise exception 'TES GAGAL 2: poin terisi tanpa pelanggan'; end if;

  raise notice 'Tes poin di struk: SEMUA LULUS';
end $test$;
