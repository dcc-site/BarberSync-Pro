-- "Hapus Data Contoh" menghapus SEMUA data toko (transaksi, pelanggan, staf, gaji, cabang), bukan hanya
-- data contoh, dan bisa dipanggil Owner mana pun. Toko baru dibuat tanpa data contoh, jadi fungsinya dibuang.
drop function public.clear_sample_data();
