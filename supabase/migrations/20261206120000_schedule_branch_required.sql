-- =========================================================================
-- Cabang wajib diisi untuk setiap hari kerja di jadwal mingguan (bila ada lebih dari
-- satu cabang aktif). Cabang utama staf (barbers.branch_id) tetap dipakai untuk gaji & bon,
-- dan sebagai cadangan bila jadwal hari itu belum punya cabang.
-- =========================================================================

-- Hari kerja yang cabangnya kosong diisi cabang utama staf (perilaku tetap sama).
update barber_schedules s
   set branch_id = b.branch_id
  from barbers b
 where b.id = s.barber_id and s.is_working and s.branch_id is null and b.branch_id is not null
   and exists (select 1 from branches br where br.id = b.branch_id and br.is_active);

do $do$
declare d text;
  v_old text := $a$      raise exception 'Cabang untuk hari % tidak ditemukan atau tidak aktif.', v_wd;
    end if;
$a$;
  v_new text := $a$      raise exception 'Cabang untuk hari % tidak ditemukan atau tidak aktif.', v_wd;
    end if;
    if v_set_brc and v_work and v_brc is null and (select count(*) from branches where is_active) > 1 then
      raise exception 'Pilih cabang tugas untuk hari %.',
        (array['Minggu','Senin','Selasa','Rabu','Kamis','Jumat','Sabtu'])[v_wd + 1];
    end if;
$a$;
begin
  d := pg_get_functiondef('public.save_barber_schedule(jsonb)'::regprocedure);
  if position(v_new in d) > 0 then return; end if;
  if position(v_old in d) = 0 then raise exception 'Anchor save_barber_schedule'; end if;
  execute replace(d, v_old, v_new);
end $do$;
