-- Batas cabang per paket: Pro 2 cabang, Bisnis sampai 5 cabang (Basic tetap 1).
-- Cabang di atas batas tetap bisa lewat tenants.extra_branches (tambahan cabang).
update plans set max_branches = 2 where id = 'pro';
update plans set max_branches = 5 where id = 'bisnis';
