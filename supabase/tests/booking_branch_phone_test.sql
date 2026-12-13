-- Tes nomor WhatsApp cabang di halaman booking pelanggan (public_booking_options).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare r jsonb;
begin
  insert into branches(id, name, address, phone, is_active) values ('BRC-WA1', 'Cabang WA', 'Jl. Uji', '081234567890', true);
  insert into branches(id, name, address, phone, is_active) values ('BRC-WA2', 'Cabang Tanpa Nomor', '', '', true);
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.headers', '{}', true);
  r := public_booking_options();
  if (select x->>'phone' from jsonb_array_elements(r->'branches') x where x->>'id' = 'BRC-WA1') is distinct from '081234567890' then
    raise exception 'TES GAGAL 1: nomor cabang tidak dikirim: %', r->'branches';
  end if;
  if (select x->>'phone' from jsonb_array_elements(r->'branches') x where x->>'id' = 'BRC-WA2') is distinct from '' then
    raise exception 'TES GAGAL 2: cabang tanpa nomor seharusnya string kosong';
  end if;
  raise notice 'Tes nomor WhatsApp cabang di booking: SEMUA LULUS';
end $test$;
