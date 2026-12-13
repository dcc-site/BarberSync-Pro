-- Halaman booking pelanggan: nomor WhatsApp cabang ikut dikirim agar tombol WhatsApp
-- (kirim bukti DP / konfirmasi booking) memakai nomor cabang yang dipilih, lalu nomor toko.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;
select pg_temp.tambal('public.public_booking_options()',
  $a$'id', br.id, 'name', br.name, 'address', br.address)$a$,
  $b$'id', br.id, 'name', br.name, 'address', br.address, 'phone', coalesce(br.phone, ''))$b$);
