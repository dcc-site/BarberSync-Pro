-- =========================================================================
-- Tip dibagi ke beberapa barber dalam satu transaksi.
-- - transactions.tips: daftar [{barber_id, amount, shift_id}]. Tiap bagian tip dicatat
--   ke shift (laci) barber penerimanya; penerima harus barber yang melayani di transaksi itu.
-- - transactions.tip_amount tetap berisi total tip; tip_barber_id/tip_shift_id berisi
--   penerima pertama (kompatibel dengan tampilan lama).
-- - create_transaction menerima payload.tips = [{barber_id, amount}], atau format lama
--   tip_amount + tip_barber_id.
-- =========================================================================

alter table transactions add column if not exists tips jsonb not null default '[]'::jsonb;

-- Data lama: satu penerima
update transactions
   set tips = jsonb_build_array(jsonb_build_object('barber_id', tip_barber_id, 'amount', tip_amount, 'shift_id', tip_shift_id))
 where tip_amount > 0 and tips = '[]'::jsonb and coalesce(tip_barber_id, '') <> '';

-- Ringkasan tip sebuah shift: dari bagian tip yang dicatat ke shift tersebut
create or replace function shift_tip_summary(p_shift text) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'tips_count', count(*),
    'tips_total', coalesce(sum((tp->>'amount')::numeric), 0),
    'tips_cash', coalesce(sum((tp->>'amount')::numeric) filter (where t.payment_method = 'Tunai'), 0),
    'tips_noncash', coalesce(sum((tp->>'amount')::numeric) filter (where t.payment_method <> 'Tunai'), 0))
  from transactions t cross join lateral jsonb_array_elements(t.tips) tp
  where t.status = 'paid' and t.tip_amount > 0 and tp->>'shift_id' = p_shift and (tp->>'amount')::numeric > 0
$$;
revoke all on function shift_tip_summary(text) from public, anon, authenticated;

do $do$
declare d text; a int; b int;
  v_start text := $a$  begin
    v_tip := coalesce(nullif(trim(coalesce(payload->>'tip_amount', '')), '')::numeric, 0);$a$;
  v_end text := $a$    v_tip_shift := open_shift_id(v_tip_brb);
  end if;
$a$;
begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('v_tips' in d) > 0 then return; end if;

  -- variabel baru
  if position($a$  v_tip numeric := 0; v_tip_brb text; v_tip_shift text;$a$ in d) = 0 then raise exception 'Anchor deklarasi tip'; end if;
  d := replace(d, $a$  v_tip numeric := 0; v_tip_brb text; v_tip_shift text;$a$,
                  $a$  v_tip numeric := 0; v_tip_brb text; v_tip_shift text;
  v_tips jsonb := '[]'::jsonb; tp jsonb; v_tp_amt numeric;$a$);

  -- validasi tip: daftar penerima
  a := position(v_start in d);
  b := position(v_end in d);
  if a = 0 or b = 0 or b < a then raise exception 'Anchor blok tip'; end if;
  d := left(d, a - 1) || $b$  if jsonb_typeof(payload->'tips') = 'array' and jsonb_array_length(payload->'tips') > 0 then
    for tp in select value from jsonb_array_elements(payload->'tips') loop
      begin
        v_tp_amt := coalesce(nullif(trim(coalesce(tp->>'amount', '')), '')::numeric, 0);
      exception when others then raise exception 'Nominal tip tidak valid.';
      end;
      if v_tp_amt < 0 then raise exception 'Nominal tip tidak boleh negatif.'; end if;
      if v_tp_amt > 0 then
        v_tips := v_tips || jsonb_build_array(jsonb_build_object('barber_id', coalesce(tp->>'barber_id', ''), 'amount', round(v_tp_amt)));
      end if;
    end loop;
  else
    begin
      v_tip := coalesce(nullif(trim(coalesce(payload->>'tip_amount', '')), '')::numeric, 0);
    exception when others then raise exception 'Nominal tip tidak valid.';
    end;
    if v_tip < 0 then raise exception 'Nominal tip tidak boleh negatif.'; end if;
    if v_tip > 0 then
      v_tips := jsonb_build_array(jsonb_build_object('barber_id', coalesce(nullif(payload->>'tip_barber_id', ''), v_first_brb, ''), 'amount', v_tip));
    end if;
  end if;
  v_tip := 0;
  for tp in select value from jsonb_array_elements(v_tips) loop
    if tp->>'barber_id' = '' then
      raise exception 'Tip hanya bisa dicatat untuk transaksi yang berisi layanan barber.';
    end if;
    if not exists (select 1 from jsonb_array_elements(payload->'items') i
                    where i.value->>'item_type' = 'service' and i.value->>'barber_id' = tp->>'barber_id') then
      raise exception 'Penerima tip harus barber yang melayani di transaksi ini.';
    end if;
    v_tip := v_tip + (tp->>'amount')::numeric;
  end loop;
  if (select count(distinct x->>'barber_id') from jsonb_array_elements(v_tips) x) < jsonb_array_length(v_tips) then
    raise exception 'Satu barber hanya boleh menerima satu tip per transaksi.';
  end if;
  select coalesce(jsonb_agg(x || jsonb_build_object('shift_id', open_shift_id(x->>'barber_id'))), '[]'::jsonb)
    into v_tips from jsonb_array_elements(v_tips) x;
  if jsonb_array_length(v_tips) > 0 then
    v_tip_brb := v_tips->0->>'barber_id';
    v_tip_shift := v_tips->0->>'shift_id';
  end if;
$b$ || substr(d, b + length(v_end));

  -- simpan daftar tip di transaksi
  if position($a$                           tip_amount, tip_barber_id, tip_shift_id)$a$ in d) = 0
     or position($a$          v_tip, v_tip_brb, v_tip_shift);$a$ in d) = 0 then
    raise exception 'Anchor insert transaksi';
  end if;
  d := replace(d, $a$                           tip_amount, tip_barber_id, tip_shift_id)$a$,
                  $a$                           tip_amount, tip_barber_id, tip_shift_id, tips)$a$);
  d := replace(d, $a$          v_tip, v_tip_brb, v_tip_shift);$a$,
                  $a$          v_tip, v_tip_brb, v_tip_shift, v_tips);$a$);

  -- kembalikan daftar tip (untuk struk)
  if position($a$'tip_amount', v_tip, 'tip_barber_id', v_tip_brb)$a$ in d) = 0 then raise exception 'Anchor hasil'; end if;
  d := replace(d, $a$'tip_amount', v_tip, 'tip_barber_id', v_tip_brb)$a$,
                  $a$'tip_amount', v_tip, 'tip_barber_id', v_tip_brb, 'tips', v_tips)$a$);
  execute d;
end $do$;
