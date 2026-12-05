-- Tes QRIS per cabang. Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid();
  -- contoh QRIS statis (bukan milik merchant asli), CRC dihitung ulang
  v_body text := '00020101021126570011ID.DANA.WWW011893600915300000000102090000000010303UMI51440014ID.CO.QRIS.WWW0215ID10200000000000303UMI5204581453033605802ID5913HM BARBERSHOP6008SURABAYA61056011162070703A016304';
  v_qr text;
begin
  v_qr := v_body || qris_crc16(v_body);
  -- CRC16-CCITT standar: "123456789" -> 29B1
  if qris_crc16('123456789') <> '29B1' then raise exception 'TES GAGAL 0: crc16 salah: %', qris_crc16('123456789'); end if;

  insert into auth.users(id, email) values (u_o, 'qo@t'), (u_m, 'qm@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'qo@t', 'owner', 'active'), (u_m, 'Mira', 'qm@t', 'manager', 'active');
  insert into branches(id, name, address, phone, is_active) values ('BRC-Q1', 'Cabang Q', '', '', true);

  -- 1. selain Owner ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform save_branch_qris('BRC-Q1', v_qr, true);
    raise exception 'TES GAGAL 1: manajer bisa menyimpan QRIS';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 2. Owner menyimpan QRIS valid (spasi/baris baru dibuang)
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_branch_qris('BRC-Q1', ' ' || v_qr || E'\n', false);
  if (select qris_payload from branches where id = 'BRC-Q1') <> v_qr or (select qris_dynamic from branches where id = 'BRC-Q1') then
    raise exception 'TES GAGAL 2: QRIS tidak tersimpan';
  end if;

  -- 3. checksum salah & teks bukan QRIS ditolak
  begin
    perform save_branch_qris('BRC-Q1', v_body || '0000', true);
    raise exception 'TES GAGAL 3: checksum salah diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform save_branch_qris('BRC-Q1', 'https://contoh.com', true);
    raise exception 'TES GAGAL 3: teks bukan QRIS diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 4. kosong = hapus
  perform save_branch_qris('BRC-Q1', '', true);
  if (select qris_payload from branches where id = 'BRC-Q1') <> '' then raise exception 'TES GAGAL 4: QRIS tidak terhapus'; end if;
  raise notice 'Tes QRIS cabang: SEMUA LULUS';
end $test$;
