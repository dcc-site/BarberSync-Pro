do $do$ declare d text; begin
  select pg_get_functiondef('public.save_barber(jsonb)'::regprocedure) into d;
  if position('penugasan_owner' in d) = 0 then
    if position($a$raise exception 'Cabang tidak ditemukan.'; end if;$a$ in d) = 0 then raise exception 'Anchor save_barber'; end if;
    d := replace(d, $a$raise exception 'Cabang tidak ditemukan.'; end if;$a$,
      $b$raise exception 'Cabang tidak ditemukan.'; end if;
  -- penugasan_owner: hanya owner yang boleh menentukan/mengubah cabang penempatan staf
  if (select role from profiles where id = auth.uid()) <> 'owner' then
    if v_id is not null then
      select branch_id into v_branch from barbers where id = v_id;
    else
      v_branch := my_branch();
    end if;
  end if;$b$);
    execute d;
  end if;
end $do$;
