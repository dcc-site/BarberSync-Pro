-- Tes hak akses ditegakkan di database: penyimpanan, data yang dikirim, ganti jabatan, bawaan toko baru.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid(); u_k uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  g jsonb; q text; r text; s_id text; p_id text;
begin
  insert into branches(id, name, address, phone, is_active) values ('HA-X', 'X', '', '', true);
  insert into auth.users(id, email) values (u_o, 'hao@t'), (u_m, 'ham@t'), (u_k, 'hak@t'), (u_b, 'hab@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'O', 'hao@t', 'owner', 'active'), (u_m, 'M', 'ham@t', 'manager', 'active'),
    (u_k, 'K', 'hak@t', 'admin', 'active'), (u_b, 'B', 'hab@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, staff_role, branch_id, base_salary) values
    ('HA-M', u_m, 'M', 'percent', 0, 'manager', 'HA-X', 3000000), ('HA-B', u_b, 'B', 'percent', 40, 'barber', 'HA-X', 1000000);
  insert into customers(id, name, phone) values ('HA-C', 'Pelanggan', '6281234567890');
  insert into services(id, name, price, duration_minutes) values ('HA-S', 'Cukur', 50000, 30);
  insert into products(id, name, cost_price, sell_price, stock, min_stock) values ('HA-P', 'Pomade', 30000, 50000, 5, 1);
  insert into expenses(id, category, amount, expense_date, description, recorded_by, branch_id) values ('HA-E', 'Listrik', 1000, current_date, 'x', u_o, 'HA-X');
  insert into transactions(id, invoice_no, cashier_id, subtotal, total, payment_method, status, created_at, branch_id) values ('HA-T', 'INV-HA', u_o, 1, 1, 'QRIS', 'paid', now_wib(), 'HA-X');

  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  -- modul di luar jabatan dibuang
  perform save_user_permissions(jsonb_build_object('user_id', u_k, 'modules', '["dashboard","expenses","reports"]'::jsonb));
  perform save_user_permissions(jsonb_build_object('user_id', u_m, 'modules', '["dashboard","permissions"]'::jsonb));
  perform save_user_permissions(jsonb_build_object('user_id', u_b, 'modules', '["dashboard"]'::jsonb));
  if (select string_agg(allowed_modules, '|') from user_permissions where user_id in (u_k, u_m, u_b)) <> 'dashboard|dashboard|dashboard' then raise exception 'TES GAGAL 1'; end if;

  -- semua ditolak bila hanya diberi Dashboard
  foreach q in array array[
    'M:select save_barber(''{"id":"HA-B","name":"B","commission_value":90}'')', 'M:select save_service(''{"id":"HA-S","name":"Cukur","price":1}'')',
    'M:select save_product(''{"id":"HA-P","name":"Pomade","sell_price":1}'')', 'M:select adjust_product_stock(''HA-P'', 5)',
    'M:select save_expense(''{"category":"a","description":"b","amount":1}'')', 'M:select delete_customer(''HA-C'')', 'M:select merge_customers(array[''HA-C'',''HA-D''])',
    'M:select void_transaction(''HA-T'')', 'M:select save_customer(''{"name":"z","phone":"081299988877"}'')', 'M:select update_barber_status(''HA-B'',''off'')',
    'K:select adjust_product_stock(''HA-P'', 5)', 'K:select save_customer(''{"name":"z","phone":"081299988877"}'')', 'B:select update_barber_status(''HA-M'',''off'')'] loop
    perform set_config('request.jwt.claims', json_build_object('sub', case left(q, 1) when 'M' then u_m when 'K' then u_k else u_b end)::text, true);
    begin execute substr(q, 3); raise exception 'TES GAGAL 2: lolos %', q;
    exception when others then if sqlerrm not like 'Akses ditolak: hak akses modul%' then raise exception 'TES GAGAL 2: % -> %', q, sqlerrm; end if; end;
  end loop;
  perform update_barber_status('HA-B', 'available');  -- status sendiri tetap boleh

  -- data: nomor, modal, pengeluaran, gaji, log, izin jabatan lain tidak dikirim
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  g := get_all_app_data();
  if g->>'customers' like '%81234567890%' or g->>'products' like '%cost_price%' or jsonb_array_length(g->'expenses') > 0 or jsonb_array_length(g->'stockLogs') > 0
     or exists (select 1 from jsonb_array_elements(g->'barbers') where value->>'id' = 'HA-B' and value ? 'base_salary')
     or not exists (select 1 from jsonb_array_elements(g->'barbers') where value->>'id' = 'HA-M' and value ? 'base_salary')
     or jsonb_array_length(g->'activityLogs') > 0 or jsonb_array_length(g->'permissions') > 1 or g->>'users' like '%hab@t%' then raise exception 'TES GAGAL 3'; end if;

  -- izin diberikan: kembali bisa
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_permissions('{"owner":"","manager":"dashboard,pos,customers,barbers,services,products,expenses,zzz","admin":"dashboard,pos,expenses","barber":"all"}');
  if (select string_agg(role || '=' || allowed_modules, ';' order by role) from permissions where tenant_id = app_tenant_id())
     <> 'admin=dashboard,pos;barber=all;manager=dashboard,pos,customers,barbers,services,products,expenses;owner=all' then
    raise exception 'TES GAGAL 4: %', (select string_agg(role || '=' || allowed_modules, ';' order by role) from permissions); end if;
  perform reset_user_permissions(u_m); perform reset_user_permissions(u_k);
  g := get_all_app_data();
  if g->>'products' not like '%cost_price%' or jsonb_array_length(g->'expenses') = 0 or jsonb_array_length(g->'activityLogs') = 0 then raise exception 'TES GAGAL 5: owner'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  g := get_all_app_data();
  if g->>'customers' not like '%81234567890%' or g->>'products' not like '%cost_price%' or jsonb_array_length(g->'expenses') = 0 then raise exception 'TES GAGAL 5'; end if;
  perform save_service('{"id":"HA-S","name":"Cukur","price":55000}'); perform adjust_product_stock('HA-P', 1);
  perform save_expense('{"category":"a","description":"b","amount":1}'); perform void_transaction('HA-T');
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  g := get_all_app_data();  -- kasir dengan POS: nomor pelanggan ada, modal tidak
  if g->>'customers' not like '%81234567890%' or g->>'products' like '%cost_price%' then raise exception 'TES GAGAL 6'; end if;
  perform save_customer('{"name":"Baru","phone":"081299988877"}');

  -- ganti jabatan menghapus hak khusus; ganti nama tidak
  perform set_config('request.jwt.claims', '', true);
  update profiles set name = 'B2' where id = u_b;
  if not exists (select 1 from user_permissions where user_id = u_b) then raise exception 'TES GAGAL 7'; end if;
  set local role service_role;  -- seperti fungsi admin-users
  update profiles set role = 'admin' where id = u_b;
  reset role;
  if exists (select 1 from user_permissions where user_id = u_b) then raise exception 'TES GAGAL 7b'; end if;

  if has_function_privilege('authenticated', 'can_see_customers()', 'execute') or has_function_privilege('anon', 'role_modules(text)', 'execute')
     or has_function_privilege('authenticated', 'profiles_role_changed()', 'execute') then raise exception 'TES GAGAL 8'; end if;
  raise notice 'Tes hak akses ditegakkan: SEMUA LULUS';
end $test$;
