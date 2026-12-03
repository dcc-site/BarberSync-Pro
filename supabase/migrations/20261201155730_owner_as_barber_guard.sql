do $do$ declare d text; begin
  select pg_get_functiondef('public.save_barber(jsonb)'::regprocedure) into d;
  if position('owner_barber_guard' in d) = 0 then
    if position($a$if v_name = '' then raise exception 'Nama Staff wajib diisi.'; end if;$a$ in d) = 0 then raise exception 'Anchor save_barber'; end if;
    d := replace(d, $a$if v_name = '' then raise exception 'Nama Staff wajib diisi.'; end if;$a$,
      $b$if v_name = '' then raise exception 'Nama Staff wajib diisi.'; end if;
  -- owner_barber_guard: data barber yang terhubung ke akun Owner hanya boleh diatur Owner
  if (select role from profiles where id = auth.uid()) <> 'owner' and (
       exists (select 1 from profiles where id = v_uid and role = 'owner')
       or (v_id is not null and exists (select 1 from barbers b join profiles p on p.id = b.user_id where b.id = v_id and p.role = 'owner'))) then
    raise exception 'Data barber milik Owner hanya dapat diubah oleh Owner.';
  end if;
  if v_uid is not null and exists (select 1 from barbers where user_id = v_uid and (v_id is null or id <> v_id)) then
    raise exception 'Akun ini sudah terdaftar sebagai barber.';
  end if;$b$);
    execute d;
  end if;
end $do$;
