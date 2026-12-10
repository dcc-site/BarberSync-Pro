-- Harga normal paket Pro diubah menjadi Rp179.000/bulan (tahunan Rp1.799.000, ditulis di halaman /mulai).
update plans set price_month = 179000 where id = 'pro';
