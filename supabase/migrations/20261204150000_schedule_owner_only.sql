-- Jadwal kerja hanya dapat diubah oleh Owner.
-- Barber & manajer tetap dapat melihat jadwal (lewat get_all_app_data), tetapi tidak dapat
-- menyimpan jadwal mingguan, slot booking per tanggal, maupun libur.
do $do$
declare f text; d text;
begin
  foreach f in array array['save_barber_schedule(jsonb)', 'save_barber_slot_day(jsonb)', 'delete_barber_slot_day(text,text)',
                           'save_barber_time_off(jsonb)', 'delete_barber_time_off(text)'] loop
    select pg_get_functiondef(('public.' || f)::regprocedure) into d;
    if position('Hanya Owner yang dapat mengubah jadwal kerja' in d) > 0 then continue; end if;
    if position($a$app_assert(array['owner','manager','barber']);$a$ in d) = 0 then
      raise exception 'Anchor %', f;
    end if;
    d := replace(d, $a$app_assert(array['owner','manager','barber']);$a$,
      $b$app_assert(array['owner','manager','barber']);
  if (select role from profiles where id = auth.uid()) is distinct from 'owner' then
    raise exception 'Hanya Owner yang dapat mengubah jadwal kerja. Hubungi Owner untuk perubahan jadwal.';
  end if;$b$);
    execute d;
  end loop;
end $do$;
