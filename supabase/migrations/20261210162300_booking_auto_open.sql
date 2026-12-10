-- Slot booking otomatis dari jadwal kerja mingguan.
-- Bila Owner mengaktifkan pengaturan toko booking_auto_open = 'true', pelanggan dapat
-- booking online pada setiap hari kerja barber menurut jadwal kerja mingguan, dengan jam
-- dan kuota/hari dari jadwal itu, tanpa perlu membuka slot per tanggal.
-- Slot booking tanggal khusus tetap berlaku dan mengalahkan jadwal mingguan.
-- Libur seharian dan hari yang tidak dicentang di jadwal tetap tertutup.
-- Pengaturan mati (bawaan): perilaku lama, booking hanya pada tanggal yang dibuka.
create or replace function barber_booking_open(p_barber text, p_date date) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from barber_slot_days where barber_id = p_barber and slot_date = p_date)
      or (coalesce((select value from shop_settings where key = 'booking_auto_open'), '') = 'true'
          and coalesce((select w.working from barber_window(p_barber, p_date) w), false))
$$;
alter function barber_booking_open(text, date) owner to barbersync_app;
revoke all on function barber_booking_open(text, date) from public, anon, authenticated;
