-- Status shift semua barber untuk Kasir (POS).
-- Kasir, admin, dan barber hanya menerima data shift miliknya sendiri, sehingga di pilihan barber
-- Kasir barber lain selalu tampil "(belum buka shift)" walau sebenarnya sudah buka shift.
-- 'openShifts' berisi shift yang sedang terbuka (barber, cabang, jam buka) untuk semua barber toko,
-- tanpa data sensitif (modal kas, lokasi, catatan).
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;
select pg_temp.tambal(f,
  $a$'serverDate', today_wib(),$a$,
  $b$'serverDate', today_wib(),
    'openShifts', (select coalesce(jsonb_agg(jsonb_build_object('barber_id', sh.barber_id, 'branch_id', sh.branch_id,
        'opened_at', sh.opened_at) order by sh.opened_at), '[]'::jsonb)
      from barber_shifts sh where sh.closed_at is null),$b$)
from unnest(array['public.get_all_app_data()', 'public.get_live_updates()']) f;
