create or replace function now_wib() returns text
language sql stable as $$
  select to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM-DD"T"HH24:MI:SS"+07:00"')
$$;

create or replace function today_wib() returns text
language sql stable as $$
  select to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM-DD')
$$;

create or replace function gen_id(prefix text) returns text
language sql volatile as $$
  select prefix || '-' || to_char(now() at time zone 'Asia/Jakarta', 'YYMMDDHH24MISS')
         || '-' || substr(md5(random()::text || clock_timestamp()::text), 1, 6)
$$;

create or replace function norm_phone(p text) returns text
language plpgsql immutable as $$
declare v text := regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g');
begin
  if left(v, 1) = '0' then v := '62' || substr(v, 2); end if;
  return v;
end $$;

create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null,
  email text not null unique,
  role text not null check (role in ('owner','manager','admin','barber')),
  status text not null default 'active',
  created_at text not null default now_wib()
);

create table if not exists barbers (
  id text primary key,
  user_id uuid references profiles(id) on delete set null,
  name text not null,
  specialty text not null default '',
  commission_type text not null default 'percent',
  commission_value numeric not null default 0,
  bonus_target numeric not null default 0,
  bonus_amount numeric not null default 0,
  status text not null default 'available',
  bonus_type text not null default 'fixed',
  base_salary numeric not null default 0,
  salary_protection numeric not null default 0,
  staff_role text not null default 'barber'
);

create table if not exists customers (
  id text primary key,
  name text not null,
  phone text not null default '',
  favorite_barber_id text not null default '',
  hair_notes text not null default '',
  total_visits int not null default 0,
  loyalty_points int not null default 0,
  created_at text not null default now_wib()
);

create table if not exists services (
  id text primary key,
  name text not null,
  category text not null default 'Haircut',
  duration_minutes int not null default 30,
  price numeric not null default 0,
  is_active boolean not null default true
);

create table if not exists products (
  id text primary key,
  name text not null,
  sku text not null default '',
  category text not null default 'Styling',
  cost_price numeric not null default 0,
  sell_price numeric not null default 0,
  stock int not null default 0,
  min_stock int not null default 0,
  is_active boolean not null default true
);

create table if not exists appointments (
  id text primary key,
  type text not null default 'booking',
  queue_number text not null default '',
  customer_id text not null,
  barber_id text not null,
  service_id text not null,
  appointment_date date not null,
  appointment_time text not null default '',
  status text not null default 'pending',
  notes text not null default '',
  created_at text not null default now_wib()
);

create table if not exists transactions (
  id text primary key,
  invoice_no text not null unique,
  customer_id text not null default '',
  cashier_id uuid,
  subtotal numeric not null default 0,
  discount_total numeric not null default 0,
  total numeric not null default 0,
  payment_method text not null default 'Tunai',
  cash_received numeric not null default 0,
  change_amount numeric not null default 0,
  status text not null default 'paid',
  created_at text not null default now_wib()
);

create table if not exists transaction_items (
  id text primary key,
  transaction_id text not null,
  item_type text not null,
  item_id text not null default '',
  item_name text not null default '',
  barber_id text not null default '',
  qty numeric not null default 1,
  unit_price numeric not null default 0,
  discount numeric not null default 0,
  subtotal numeric not null default 0,
  commission_amount numeric not null default 0
);

create table if not exists stock_logs (
  id text primary key,
  product_id text not null,
  change_type text not null,
  qty_change numeric not null default 0,
  stock_after numeric not null default 0,
  reference_id text not null default '',
  notes text not null default '',
  created_at text not null default now_wib()
);

create table if not exists commission_payouts (
  id text primary key,
  barber_id text not null,
  period_label text not null,
  total_commission numeric not null default 0,
  bonus_amount numeric not null default 0,
  total_paid numeric not null default 0,
  status text not null default 'paid',
  paid_at text not null default '',
  recorded_by uuid
);

create table if not exists expenses (
  id text primary key,
  category text not null,
  description text not null,
  amount numeric not null,
  expense_date date not null default current_date,
  recorded_by uuid,
  created_at text not null default now_wib()
);

create table if not exists shop_settings (
  key text primary key,
  value text not null default ''
);

create table if not exists activity_logs (
  id text primary key,
  user_id text not null default 'SYSTEM',
  action text not null,
  details text not null default '',
  created_at text not null default now_wib()
);

create table if not exists permissions (
  role text primary key,
  allowed_modules text not null default ''
);

create table if not exists branches (
  id text primary key,
  name text not null,
  address text not null default '',
  phone text not null default '',
  is_active boolean not null default true,
  created_at text not null default now_wib()
);

create index if not exists idx_trx_created on transactions(created_at);
create index if not exists idx_items_trx on transaction_items(transaction_id);
create index if not exists idx_apt_date on appointments(appointment_date);
create index if not exists idx_stock_prod on stock_logs(product_id);

alter table profiles           enable row level security;
alter table barbers            enable row level security;
alter table customers          enable row level security;
alter table services           enable row level security;
alter table products           enable row level security;
alter table appointments       enable row level security;
alter table transactions       enable row level security;
alter table transaction_items  enable row level security;
alter table stock_logs         enable row level security;
alter table commission_payouts enable row level security;
alter table expenses           enable row level security;
alter table shop_settings      enable row level security;
alter table activity_logs      enable row level security;
alter table permissions        enable row level security;
alter table branches           enable row level security;

revoke all on all tables in schema public from anon, authenticated;
alter default privileges in schema public revoke all on tables from anon, authenticated;
