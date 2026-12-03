insert into permissions(role, allowed_modules) values
  ('owner',   'all'),
  ('manager', 'dashboard,pos,booking,queue,customers,commissions,reports,permissions'),
  ('admin',   'dashboard,pos,booking,queue'),
  ('barber',  'dashboard,pos,booking,queue,commissions')
on conflict (role) do nothing;

insert into shop_settings(key, value) values
  ('shop_name', 'BarberSync Pro Barbershop'),
  ('shop_address', 'Jl. Raya Darmo No. 88, Surabaya'),
  ('shop_phone', '6281234567890'),
  ('logo_url', ''),
  ('receipt_footer', 'Terima kasih telah berkunjung! Simpan struk ini sebagai bukti transaksi sah.'),
  ('bonus_policy', 'Bonus diberikan otomatis apabila total omzet layanan barber mencapai target bulanan.'),
  ('loyalty_points_per_amount', '10000'),
  ('loyalty_points_earned', '10'),
  ('loyalty_redemption_rate', '1000')
on conflict (key) do nothing;

insert into services(id, name, category, duration_minutes, price, is_active) values
  ('SRV-001', 'Gentleman Haircut + Wash', 'Haircut', 45, 65000, true),
  ('SRV-002', 'Skin Fade & Hair Styling', 'Haircut', 50, 75000, true),
  ('SRV-003', 'Kids Haircut (< 12 Tahun)', 'Haircut', 30, 45000, true),
  ('SRV-004', 'Beard Trim & Hot Towel Shave', 'Grooming', 30, 40000, true),
  ('SRV-005', 'Hair Spa & Scalp Massage', 'Treatment', 45, 85000, true),
  ('SRV-006', 'Natural Black / Brown Coloring', 'Coloring', 60, 150000, true)
on conflict (id) do nothing;

insert into products(id, name, sku, category, cost_price, sell_price, stock, min_stock, is_active) values
  ('PRD-001', 'BarberSync Waterbased Pomade 100g', 'PMD-001', 'Styling', 45000, 85000, 18, 5, true),
  ('PRD-002', 'Matte Clay Strong Hold 80g', 'CLY-002', 'Styling', 50000, 95000, 12, 5, true),
  ('PRD-003', 'Sea Salt Texturizing Spray 150ml', 'SPR-003', 'Styling', 40000, 75000, 4, 5, true),
  ('PRD-004', 'Cooling Menthol Hair Tonic 100ml', 'TNC-004', 'Hair Care', 30000, 60000, 15, 5, true),
  ('PRD-005', 'Beard Softener & Growth Oil 30ml', 'BRD-005', 'Beard Care', 45000, 90000, 3, 5, true)
on conflict (id) do nothing;

insert into branches(id, name, address, phone, is_active) values
  ('BRC-001', 'Cabang Pusat Darmo', 'Jl. Raya Darmo No. 88, Surabaya', '031567890', true)
on conflict (id) do nothing;
