-- Toko lama yang paketnya tanpa halaman Hak Akses (Basic, Pro) masih memakai izin manajer bawaan lama dan
-- pemiliknya tidak bisa mengubahnya sendiri. Samakan dengan bawaan toko baru. Hanya baris yang masih persis
-- bawaan lama; izin yang pernah diatur dan toko yang punya halaman Hak Akses tidak diubah.
update permissions p set allowed_modules = array_to_string(role_modules('manager'), ',')
  from tenants t join plans pl on pl.id = t.plan
 where t.id = p.tenant_id and p.role = 'manager'
   and not 'permissions' = any(pl.features)
   and p.allowed_modules = 'dashboard,pos,booking,queue,customers,commissions,reports,permissions';
