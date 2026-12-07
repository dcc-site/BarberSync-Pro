-- Fungsi trigger tidak perlu dipanggil lewat API; trigger tetap berjalan tanpa hak EXECUTE.
revoke execute on function public.guard_seller_changes() from public, anon, authenticated;
