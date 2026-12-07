-- =========================================================================
-- Owner mengubah cabang di jadwal HARI INI saat staf sudah membuka shift:
-- shift yang sedang terbuka ikut pindah ke cabang baru, selama shift itu belum
-- punya transaksi (agar laci kas & laporan tidak tercampur). Bila sudah ada
-- transaksi, shift tidak dipindah dan Owner mendapat peringatan.
-- =========================================================================

create or replace function move_open_shift_to_schedule(p_barber text) returns int
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_today date := (now() at time zone 'Asia/Jakarta')::date; v_n int;
begin
  update barber_shifts sh set branch_id = s.branch_id, edited = true
    from barber_schedules s
   where sh.barber_id = p_barber and sh.closed_at is null and sh.shift_date = v_today
     and s.barber_id = p_barber and s.weekday = extract(dow from v_today)::int
     and s.is_working and s.branch_id is not null
     and sh.branch_id is distinct from s.branch_id
     and exists (select 1 from branches br where br.id = s.branch_id and br.is_active)
     and not exists (select 1 from transactions t where t.shift_id = sh.id);
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function move_open_shift_to_schedule(text) from public, anon, authenticated;

do $do$
declare d text;
  v_old text := $a$  perform log_activity('SAVE_SCHEDULE', 'Memperbarui jadwal kerja barber ' || v_barber);
  return jsonb_build_object('success', true, 'message', 'Jadwal kerja berhasil disimpan.');$a$;
  v_new text := $a$  perform log_activity('SAVE_SCHEDULE', 'Memperbarui jadwal kerja barber ' || v_barber);
  -- shift hari ini yang masih terbuka di cabang lain ikut pindah (bila belum ada transaksi)
  if move_open_shift_to_schedule(v_barber) > 0 then
    return jsonb_build_object('success', true, 'message', 'Jadwal kerja berhasil disimpan. Shift yang sedang berjalan ikut dipindah ke cabang sesuai jadwal hari ini.');
  end if;
  if exists (select 1 from barber_shifts sh join barber_schedules s on s.barber_id = sh.barber_id
              where sh.barber_id = v_barber and sh.closed_at is null
                and sh.shift_date = (now() at time zone 'Asia/Jakarta')::date
                and s.weekday = extract(dow from (now() at time zone 'Asia/Jakarta'))::int
                and s.is_working and s.branch_id is not null and sh.branch_id is distinct from s.branch_id) then
    return jsonb_build_object('success', true, 'message', 'Jadwal kerja disimpan. Perhatian: shift yang sedang berjalan sudah punya transaksi di cabang lain, jadi tidak dipindah. Minta staf menutup shift lalu membukanya lagi agar tercatat di cabang sesuai jadwal.');
  end if;
  return jsonb_build_object('success', true, 'message', 'Jadwal kerja berhasil disimpan.');$a$;
begin
  d := pg_get_functiondef('public.save_barber_schedule(jsonb)'::regprocedure);
  if position('move_open_shift_to_schedule' in d) > 0 then return; end if;
  if position(v_old in d) = 0 then raise exception 'Anchor save_barber_schedule'; end if;
  execute replace(d, v_old, v_new);
end $do$;

-- Rapikan shift yang sudah terlanjur berbeda dengan jadwal hari ini (tanpa transaksi)
select move_open_shift_to_schedule(b.id) from barbers b;
