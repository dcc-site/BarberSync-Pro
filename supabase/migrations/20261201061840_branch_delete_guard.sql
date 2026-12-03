create or replace function delete_branch(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  if exists (select 1 from transactions where branch_id = p_id)
     or exists (select 1 from expenses where branch_id = p_id)
     or exists (select 1 from commission_payouts where branch_id = p_id) then
    raise exception 'Cabang ini sudah punya transaksi/pengeluaran/pencairan sehingga tidak bisa dihapus agar laporan tetap utuh. Nonaktifkan cabang saja.';
  end if;
  delete from branches where id = p_id;
  if not found then raise exception 'Cabang tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Cabang berhasil dihapus.');
end $$;
