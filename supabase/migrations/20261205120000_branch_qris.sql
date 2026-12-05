-- QRIS per cabang.
-- Owner menyimpan isi kode QRIS (teks hasil pindai gambar QRIS toko) untuk tiap cabang.
-- Kasir menampilkan QRIS tersebut di layar saat pembayaran. Bila qris_dynamic = true,
-- aplikasi menyisipkan nominal transaksi ke QR (pelanggan tidak perlu mengetik nominal).
-- Konfirmasi pembayaran tetap dilakukan kasir secara manual.
alter table branches add column if not exists qris_payload text not null default '';
alter table branches add column if not exists qris_dynamic boolean not null default true;

-- CRC16-CCITT (poly 0x1021, awal 0xFFFF), dipakai untuk memeriksa kode QRIS (tag 63)
create or replace function qris_crc16(p text) returns text
language plpgsql immutable set search_path = public, pg_temp as $$
declare b bytea := convert_to(p, 'UTF8'); crc int := 65535; i int; j int;
begin
  for i in 0 .. length(b) - 1 loop
    crc := crc # (get_byte(b, i) << 8);
    for j in 1 .. 8 loop
      if (crc & 32768) <> 0 then crc := ((crc << 1) # 4129) & 65535;
      else crc := (crc << 1) & 65535;
      end if;
    end loop;
  end loop;
  return upper(lpad(to_hex(crc), 4, '0'));
end $$;
revoke all on function qris_crc16(text) from public, anon, authenticated;

create or replace function save_branch_qris(p_branch_id text, p_payload text, p_dynamic boolean default true) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v text := btrim(coalesce(p_payload, ''), E' \t\r\n');
begin
  perform app_assert(array['owner']);
  if not exists (select 1 from branches where id = p_branch_id) then
    raise exception 'Cabang tidak ditemukan.';
  end if;
  if v <> '' then
    if char_length(v) < 40 or char_length(v) > 512 or left(v, 6) <> '000201' or substr(v, char_length(v) - 7, 4) <> '6304' then
      raise exception 'Kode QRIS tidak valid. Pastikan gambar yang diunggah adalah QRIS toko.';
    end if;
    if qris_crc16(left(v, char_length(v) - 4)) <> upper(right(v, 4)) then
      raise exception 'Kode QRIS rusak (checksum tidak cocok). Coba unggah gambar QRIS yang lebih jelas.';
    end if;
  end if;
  update branches set qris_payload = v, qris_dynamic = coalesce(p_dynamic, true) where id = p_branch_id;
  perform log_activity('SAVE_QRIS', case when v = '' then 'Menghapus' else 'Menyimpan' end || ' QRIS cabang ' || p_branch_id);
  return jsonb_build_object('success', true,
    'message', case when v = '' then 'QRIS cabang dihapus.' else 'QRIS cabang berhasil disimpan.' end);
end $$;
revoke all on function save_branch_qris(text, text, boolean) from public, anon;
grant execute on function save_branch_qris(text, text, boolean) to authenticated;
