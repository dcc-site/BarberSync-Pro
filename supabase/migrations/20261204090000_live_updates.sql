-- Pembaruan langsung (ringan) untuk aplikasi yang sedang terbuka:
-- booking/antrean mulai kemarin, shift kemarin & hari ini, dan data pelanggan
-- yang dirujuk booking tersebut. Dipanggil berkala oleh aplikasi (sekitar tiap menit)
-- agar booking baru & status shift terlihat tanpa menekan "Sinkronkan".
-- Aturan akses sama dengan get_all_app_data.
create or replace function get_live_updates() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_role text;
  v_uid uuid := auth.uid();
  v_priv boolean;
  v_my_barber text;
  v_branch text;
  v_from date;
begin
  v_role := app_assert(null);
  v_priv := v_role in ('owner', 'manager');
  select id into v_my_barber from barbers where user_id = v_uid limit 1;
  v_branch := my_branch();
  v_from := today_wib()::date - 1;

  return jsonb_build_object(
    'serverDate', today_wib(),
    'sinceDate', v_from,
    'appointments', (select coalesce(jsonb_agg(to_jsonb(a) order by a.appointment_date, a.appointment_time), '[]'::jsonb)
        from appointments a where a.appointment_date >= v_from),
    'customers', (select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at), '[]'::jsonb)
        from customers c where c.id in (select a.customer_id from appointments a where a.appointment_date >= v_from)),
    'barberShifts', (select coalesce(jsonb_agg(to_jsonb(sh) - array['open_lat','open_lng','open_acc','close_lat','close_lng','close_acc']
          || case when v_priv then jsonb_build_object('open_lat', sh.open_lat, 'open_lng', sh.open_lng, 'open_acc', sh.open_acc,
                                                       'close_lat', sh.close_lat, 'close_lng', sh.close_lng, 'close_acc', sh.close_acc)
                  else '{}'::jsonb end
          order by sh.opened_at), '[]'::jsonb)
        from barber_shifts sh
        where sh.shift_date >= v_from
          and (v_priv and (v_branch is null or sh.branch_id = v_branch) or sh.barber_id = v_my_barber))
  );
end $$;
revoke all on function get_live_updates() from public, anon;
grant execute on function get_live_updates() to authenticated;
