-- Gabungkan pelanggan ganda (nomor WhatsApp sama) menjadi satu data. Hanya Owner dan Manajer.
-- * Yang dipertahankan: poin terbanyak; bila sama, kunjungan terbanyak, lalu yang paling lama terdaftar.
-- * Poin dan kunjungan dijumlahkan; riwayat transaksi dan booking dipindahkan.
-- * Barber favorit diisi bila kosong; catatan potongan digabung tanpa mengulang.
-- * Data yang digabungkan diarsipkan dengan poin 0, tidak dihapus. Rinciannya dicatat di activity_logs.
create function merge_customers(p_ids text[]) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_tenant text := coalesce(current_tenant_id(), default_tenant_id());
  v_ids text[]; v_n int; v_keys int; v_key text; keep customers%rowtype; o customers%rowtype;
  v_pts int; v_vis int; v_fav text; v_notes text; v_log text := ''; v_others text[];
begin
  perform app_assert(array['owner','manager']);
  select array_agg(distinct x) into v_ids from unnest(p_ids) x where x is not null;
  if coalesce(array_length(v_ids, 1), 0) < 2 then raise exception 'Pilih minimal 2 pelanggan untuk digabungkan.'; end if;

  -- tahan penyimpanan pelanggan, transaksi, dan booking baru sampai selesai
  perform pg_advisory_xact_lock(hashtext('bs_customer:' || v_tenant));
  perform pg_advisory_xact_lock(hashtext('bs_create_transaction:' || v_tenant));
  perform pg_advisory_xact_lock(hashtext('bs_appointment'));
  perform 1 from customers where id = any(v_ids) order by id for update;

  select count(*), count(distinct regexp_replace(norm_phone(phone), '^(62)?0*', '')), min(regexp_replace(norm_phone(phone), '^(62)?0*', ''))
    into v_n, v_keys, v_key from customers where id = any(v_ids) and archived_at is null;
  if v_n <> array_length(v_ids, 1) then
    raise exception 'Data pelanggan sudah berubah. Muat ulang aplikasi lalu coba lagi.';
  end if;
  if v_keys <> 1 or char_length(v_key) < 8 then
    raise exception 'Hanya pelanggan dengan nomor WhatsApp yang sama yang bisa digabungkan.';
  end if;

  select * into keep from customers where id = any(v_ids)
   order by loyalty_points desc, total_visits desc, created_at, id limit 1;
  v_others := array_remove(v_ids, keep.id);
  v_pts := keep.loyalty_points; v_vis := keep.total_visits;
  v_fav := coalesce(keep.favorite_barber_id, ''); v_notes := trim(coalesce(keep.hair_notes, ''));
  for o in select * from customers where id = any(v_others) order by loyalty_points desc, total_visits desc, created_at, id loop
    v_pts := v_pts + o.loyalty_points; v_vis := v_vis + o.total_visits;
    if v_fav = '' then v_fav := coalesce(o.favorite_barber_id, ''); end if;
    if trim(coalesce(o.hair_notes, '')) <> '' and position(trim(o.hair_notes) in v_notes) = 0 then
      v_notes := concat_ws(' | ', nullif(v_notes, ''), trim(o.hair_notes));
    end if;
    v_log := v_log || '; ' || o.name || ' [' || o.id || '] ' || o.loyalty_points || ' poin, ' || o.total_visits || 'x';
  end loop;

  update transactions set customer_id = keep.id where customer_id = any(v_others);
  update appointments set customer_id = keep.id where customer_id = any(v_others);
  update customers set loyalty_points = 0, total_visits = 0, archived_at = now_wib() where id = any(v_others);
  update customers set loyalty_points = v_pts, total_visits = v_vis, favorite_barber_id = v_fav, hair_notes = v_notes
   where id = keep.id;
  perform log_activity('MERGE_CUSTOMERS', keep.name || ' [' || keep.id || '] ' || keep.loyalty_points || ' poin, ' ||
    keep.total_visits || 'x menerima gabungan' || v_log);
  return jsonb_build_object('success', true, 'id', keep.id, 'loyalty_points', v_pts, 'total_visits', v_vis,
    'message', 'Berhasil digabungkan ke ' || keep.name || ': ' || v_pts || ' poin, ' || v_vis || 'x kunjungan.');
end $$;
alter function merge_customers(text[]) owner to barbersync_app;
revoke all on function merge_customers(text[]) from public, anon;
grant execute on function merge_customers(text[]) to authenticated;
