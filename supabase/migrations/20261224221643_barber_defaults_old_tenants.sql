-- Izin barber bawaan toko lama belum memuat Jadwal dan Slot Booking, dan pemilik toko yang paketnya tanpa
-- halaman Hak Akses (Basic, Pro) tidak bisa menambahkannya. Samakan dengan bawaan toko baru. Hanya baris yang
-- masih persis bawaan lama; batas fitur per paket tetap berlaku.
update permissions p set allowed_modules = 'dashboard,pos,booking,queue,schedule,booking_slots,commissions'
  from tenants t join plans pl on pl.id = t.plan
 where t.id = p.tenant_id and p.role = 'barber'
   and not 'permissions' = any(pl.features)
   and p.allowed_modules = 'dashboard,pos,booking,queue,commissions';
