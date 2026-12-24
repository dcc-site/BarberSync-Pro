-- Komisi produk: diatur per produk (nominal Rp per pcs atau persen), 0 = tanpa komisi.
-- * Diberikan ke barber yang dipilih sebagai penjual di Kasir. Staf berposisi kasir tidak bisa menerima.
-- * Persen dihitung dari harga setelah diskon; nominal tidak pernah melebihi harga bersihnya.
-- * Di gaji berdiri sendiri (product_commission): tidak dihitung dalam proteksi gaji maupun target bonus.
-- * Pencatatan pembayaran gaji memakai kolom komisi yang sama (total_commission).
-- * Transaksi lama tidak berubah.
alter table products
  add column commission_type text not null default 'fixed' check (commission_type in ('fixed', 'percent')),
  add column commission_value numeric not null default 0 check (commission_value >= 0);

create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

-- save_product: aplikasi versi lama yang tidak mengirim komisi tidak menghapus nilai yang ada
select pg_temp.tambal('public.save_product(jsonb)', $a$  v_prev int; v_new text;$a$,
  $b$  v_ctype text := coalesce(nullif(payload->>'commission_type', ''), 'fixed');
  v_cval numeric := coalesce(nullif(payload->>'commission_value', '')::numeric, 0);
  v_prev int; v_new text;$b$);
select pg_temp.tambal('public.save_product(jsonb)', $a$  if v_id is not null then
    select stock into v_prev$a$, $b$  if v_ctype not in ('fixed', 'percent') or v_cval < 0 then raise exception 'Komisi produk tidak valid.'; end if;
  if v_ctype = 'percent' and v_cval > 100 then raise exception 'Komisi produk maksimal 100%%.'; end if;
  if v_ctype = 'fixed' and v_cval > v_sell then raise exception 'Komisi produk tidak boleh melebihi harga jual.'; end if;

  if v_id is not null then
    select stock into v_prev$b$);
select pg_temp.tambal('public.save_product(jsonb)', $a$min_stock = v_min, is_active = v_active
     where id = v_id;$a$, $b$min_stock = v_min, is_active = v_active,
           commission_type = case when payload ? 'commission_value' then v_ctype else commission_type end,
           commission_value = case when payload ? 'commission_value' then v_cval else commission_value end
     where id = v_id;$b$);
select pg_temp.tambal('public.save_product(jsonb)', $a$sell_price, stock, min_stock, is_active)$a$,
  $b$sell_price, stock, min_stock, is_active, commission_type, commission_value)$b$);
select pg_temp.tambal('public.save_product(jsonb)', $a$v_cost, v_sell, v_stock, v_min, v_active);$a$,
  $b$v_cost, v_sell, v_stock, v_min, v_active, v_ctype, v_cval);$b$);

-- create_transaction
select pg_temp.tambal('public.create_transaction(jsonb)', $a$        raise exception 'Produk "%" tidak ditemukan di database.', it->>'item_name';
      end if;$a$, $b$        raise exception 'Produk "%" tidak ditemukan di database.', it->>'item_name';
      end if;
      if coalesce(it->>'barber_id', '') <> '' and exists (select 1 from products where id = it->>'item_id' and commission_value > 0)
         and not exists (select 1 from barbers where id = it->>'barber_id' and archived_at is null and coalesce(staff_role, 'barber') <> 'cashier') then
        raise exception 'Penjual produk "%" harus barber. Kasir tidak menerima komisi produk.', it->>'item_name';
      end if;$b$);
select pg_temp.tambal('public.create_transaction(jsonb)', $a$    v_comm := 0;

    if it->>'item_type' = 'service' then$a$, $b$    v_comm := 0;

    if it->>'item_type' = 'product' then
      select * into prod from products where id = it->>'item_id';
      if prod.commission_value > 0 and coalesce(it->>'barber_id', '') <> '' then
        -- harga bersih: setelah diskon item dan bagian proporsional diskon total / tukar poin
        v_net_item := greatest(0, v_itemsub - case when v_sub > 0 then v_order_disc * v_itemsub / v_sub else 0 end);
        v_comm := case when prod.commission_type = 'percent' then round(v_net_item * prod.commission_value / 100)
                       else least(prod.commission_value * v_qty, round(v_net_item)) end;
      else
        it := it || '{"barber_id":""}'::jsonb;  -- produk tanpa komisi tidak mencatat penjual
      end if;
    end if;

    if it->>'item_type' = 'service' then$b$);

-- laporan shift: komisi hanya milik pemilik shift (produk bisa dijual barber lain di laci yang sama)
select pg_temp.tambal('public.shift_cash_summary(text)', $a$(select coalesce(sum(commission_amount), 0) from it),$a$,
  $b$(select coalesce(sum(commission_amount), 0) from it
                    where barber_id = (select s.barber_id from barber_shifts s where s.id = p_shift)),$b$);

-- payroll_calc
select pg_temp.tambal('public.payroll_calc(text,text)', $a$v_pallow numeric := 0;$a$, $b$v_pallow numeric := 0; v_prod numeric := 0;$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$  select eligible, note, true into$a$, $b$  select coalesce(sum(i.commission_amount), 0) into v_prod
    from transaction_items i join transactions t on t.id = i.transaction_id
   where i.barber_id = p_barber and i.item_type = 'product'
     and t.status = 'paid' and left(t.created_at, 7) = p_month;

  select eligible, note, true into$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$v_total := v_base + v_comm + v_prot + v_bonus + v_allow;$a$, $b$v_total := v_base + v_comm + v_prod + v_prot + v_bonus + v_allow;$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$'commission', v_comm, 'protection'$a$, $b$'commission', v_comm, 'product_commission', v_prod, 'protection'$b$);
select pg_temp.tambal('public.payroll_calc(text,text)', $a$greatest(v_comm + v_prot - v_pcomm, 0)$a$, $b$greatest(v_comm + v_prod + v_prot - v_pcomm, 0)$b$);

-- payroll_split
select pg_temp.tambal('public.payroll_split(text,text)', $a$v_pallow numeric := 0;$a$, $b$v_pallow numeric := 0; v_prod numeric;$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$where i.barber_id = p_barber and i.item_type = 'service' and t.status = 'paid' and left(t.created_at, 7) = p_month
    union$a$, $b$where i.barber_id = p_barber and (i.item_type = 'service' or i.commission_amount > 0) and t.status = 'paid' and left(t.created_at, 7) = p_month
    union$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$and coalesce(t.branch_id, v_home) = br;

    select count(*), count(*) filter$a$, $b$and coalesce(t.branch_id, v_home) = br;
    select coalesce(sum(i.commission_amount), 0) into v_prod
      from transaction_items i join transactions t on t.id = i.transaction_id
     where i.barber_id = p_barber and i.item_type = 'product' and t.status = 'paid'
       and left(t.created_at, 7) = p_month and coalesce(t.branch_id, v_home) = br;

    select count(*), count(*) filter$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$v_total := v_base + v_comm + v_prot + v_bonus + v_allow;$a$, $b$v_total := v_base + v_comm + v_prod + v_prot + v_bonus + v_allow;$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$'commission', v_comm,$a$, $b$'commission', v_comm, 'product_commission', v_prod,$b$);
select pg_temp.tambal('public.payroll_split(text,text)', $a$greatest(v_comm + v_prot - v_pcomm, 0)$a$, $b$greatest(v_comm + v_prod + v_prot - v_pcomm, 0)$b$);
