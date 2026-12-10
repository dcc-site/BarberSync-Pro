-- Koreksi: harga normal paket Pro Rp179.900/bulan (tahunan 10x = Rp1.799.000).
update plans set price_month = 179900 where id = 'pro';
