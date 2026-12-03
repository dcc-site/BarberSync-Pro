do $do$ declare d text; begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('belum ditugaskan' in d) = 0 then
    if position($a$v_branch := coalesce(my_branch(), nullif(payload->>'branch_id', ''));$a$ in d) = 0 then raise exception 'Anchor create_transaction'; end if;
    d := replace(d, $a$v_branch := coalesce(my_branch(), nullif(payload->>'branch_id', ''));$a$,
      $b$if (select role from profiles where id = v_uid) = 'owner' then
    v_branch := nullif(payload->>'branch_id', '');
  else
    v_branch := my_branch();
    if v_branch is null and exists (select 1 from branches where is_active) then
      raise exception 'Akun Anda belum ditugaskan ke cabang. Hubungi Owner untuk mengatur penugasan cabang sebelum membuat transaksi.';
    end if;
  end if;$b$);
    execute d;
  end if;
end $do$;
