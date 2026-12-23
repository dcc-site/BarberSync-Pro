-- Cegah pelanggan ganda: satu nomor WhatsApp hanya untuk satu pelanggan aktif per toko.
-- * 0812..., 62812..., +62 812..., dan 812... dianggap nomor yang sama.
-- * Nomor pengganti yang pendek (mis. "0" atau "-") tidak diperiksa.
-- * Nomor milik pelanggan yang diarsipkan: data lamanya dipulihkan (poin dan riwayat tetap).
-- * Data ganda yang sudah ada tidak diubah dan tetap bisa diedit selama nomornya tidak diganti.
-- Nama yang sama hanya diperingatkan di aplikasi, karena dua orang bisa bernama sama.
create or replace function save_customer(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_role text; v_id text := nullif(payload->>'id', ''); v_phone text; v_new text;
  v_key text; v_old customers%rowtype; v_dup customers%rowtype; v_check boolean := true;
begin
  v_role := app_assert(array['owner','manager','admin','barber']);
  if trim(coalesce(payload->>'name', '')) = '' or trim(coalesce(payload->>'phone', '')) = '' then
    raise exception 'Nama pelanggan dan nomor WhatsApp wajib diisi.';
  end if;
  v_phone := norm_phone(payload->>'phone');
  v_key := regexp_replace(v_phone, '^(62)?0*', '');

  -- dua penyimpanan bersamaan tidak boleh sama-sama lolos
  perform pg_advisory_xact_lock(hashtext('bs_customer:' || coalesce(current_tenant_id(), default_tenant_id())));

  if v_id is not null then
    select * into v_old from customers where id = v_id;
    if not found then raise exception 'Pelanggan tidak ditemukan.'; end if;
    v_check := regexp_replace(norm_phone(v_old.phone), '^(62)?0*', '') <> v_key;
  end if;

  if v_check and char_length(v_key) >= 8 then
    select * into v_dup from customers
     where id is distinct from v_id and regexp_replace(norm_phone(phone), '^(62)?0*', '') = v_key
     order by (archived_at is not null), id limit 1;
    if found and v_dup.archived_at is null then
      raise exception 'Nomor WhatsApp ini sudah terdaftar atas nama %. Pakai data pelanggan tersebut atau periksa lagi nomornya.', v_dup.name;
    end if;
    if found and v_id is null then
      update customers
         set archived_at = null, name = trim(payload->>'name'), phone = v_phone,
             favorite_barber_id = coalesce(nullif(payload->>'favorite_barber_id', ''), favorite_barber_id),
             hair_notes = coalesce(nullif(payload->>'hair_notes', ''), hair_notes)
       where id = v_dup.id;
      return jsonb_build_object('success', true, 'id', v_dup.id, 'restored', true,
        'message', 'Nomor ini milik pelanggan lama (' || v_dup.name || '). Datanya dipulihkan beserta poin dan riwayatnya.');
    end if;
  end if;

  if v_id is not null then
    update customers
       set name = trim(payload->>'name'), phone = v_phone,
           favorite_barber_id = coalesce(payload->>'favorite_barber_id', ''),
           hair_notes = coalesce(payload->>'hair_notes', '')
     where id = v_id;
    if (payload->>'loyalty_points') is not null and v_role in ('owner','manager') then
      update customers set loyalty_points = greatest(0, round(coalesce(nullif(payload->>'loyalty_points', '')::numeric, 0)))
       where id = v_id;
    end if;
    return jsonb_build_object('success', true, 'message', 'Data pelanggan berhasil diperbarui.');
  end if;

  v_new := gen_id('CST');
  insert into customers(id, name, phone, favorite_barber_id, hair_notes, total_visits, loyalty_points)
  values (v_new, trim(payload->>'name'), v_phone, coalesce(payload->>'favorite_barber_id', ''),
          coalesce(payload->>'hair_notes', ''), 0,
          greatest(0, round(coalesce(nullif(payload->>'loyalty_points', '')::numeric, 0))));
  return jsonb_build_object('success', true, 'id', v_new, 'message', 'Pelanggan baru berhasil ditambahkan.');
end $$;
