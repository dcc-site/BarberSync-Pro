-- Nomor invoice harian yang lebih kokoh (multi-tenant).
-- * Kunci antrean create_transaction kini per toko. Sebelumnya satu kunci global, sehingga
--   pembayaran di satu toko harus menunggu pembayaran di toko lain yang terjadi bersamaan.
--   Di dalam satu toko tetap berurutan, jadi dua kasir tidak mendapat nomor yang sama.
-- * Nomor urut = nomor tertinggi hari itu + 1 (sebelumnya jumlah transaksi hari itu + 1).
--   Bila ada nomor yang hilang (misalnya baris dihapus langsung di database), cara lama
--   menghasilkan nomor yang sudah dipakai dan pembayaran gagal sepanjang hari itu.
-- * Lebih dari 9999 transaksi sehari: nomor tidak lagi terpotong ke 4 digit.
-- Untuk data yang ada, hasilnya sama dengan cara lama (nomor harian selalu berurutan tanpa celah).

do $do$
declare
  d text := pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure);
  v_lock_old text := $a$perform pg_advisory_xact_lock(hashtext('bs_create_transaction'));$a$;
  v_lock_new text := $a$perform pg_advisory_xact_lock(hashtext('bs_create_transaction:' || coalesce(current_tenant_id(), default_tenant_id())));$a$;
  v_num_old text := $a$select count(*) into v_count from transactions
   where tenant_id = coalesce(current_tenant_id(), default_tenant_id()) and invoice_no like 'INV-' || v_today || '-%';
  v_inv := 'INV-' || v_today || '-' || lpad((v_count + 1)::text, 4, '0');$a$;
  v_num_new text := $a$select coalesce(max(substr(invoice_no, 14)::int), 0) into v_count from transactions
   where tenant_id = coalesce(current_tenant_id(), default_tenant_id()) and invoice_no ~ ('^INV-' || v_today || '-[0-9]{1,9}$');
  v_inv := 'INV-' || v_today || '-' || lpad((v_count + 1)::text, greatest(4, length((v_count + 1)::text)), '0');$a$;
begin
  if (length(d) - length(replace(d, v_lock_old, ''))) / length(v_lock_old) <> 1 then
    raise exception 'Anchor kunci create_transaction tidak ditemukan / tidak unik';
  end if;
  if (length(d) - length(replace(d, v_num_old, ''))) / length(v_num_old) <> 1 then
    raise exception 'Anchor nomor invoice create_transaction tidak ditemukan / tidak unik';
  end if;
  execute replace(replace(d, v_lock_old, v_lock_new), v_num_old, v_num_new);
end $do$;
