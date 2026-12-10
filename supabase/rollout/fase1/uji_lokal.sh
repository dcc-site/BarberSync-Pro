#!/usr/bin/env bash
# Gladi resik naskah Fase 1 di PostgreSQL lokal sementara:
#   1. bangun database "seperti produksi sekarang" (migrasi s.d. 20261207090000) + data contoh;
#   2. naskah LATIHAN: harus berhenti dengan LATIHAN_BERHASIL dan tidak mengubah apa pun;
#   3. naskah PASANG: harus berhasil; struktur harus sama dengan database yang dibangun dari
#      semua migrasi; tes multi-tenant di supabase/tests harus lulus;
#   4. naskah MUNDUR (latihan lalu sungguhan): struktur dan data harus kembali seperti langkah 1.
# Pemakaian:  bash supabase/rollout/fase1/uji_lokal.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUPA="$HERE/../.."
PORT="${PGVERIFY_PORT:-55441}"
WORK="$(mktemp -d /var/tmp/barbersync-fase1.XXXXXX)"
BIN="$(dirname "$(command -v pg_ctl 2>/dev/null || ls -d /usr/lib/postgresql/*/bin/pg_ctl | tail -1)")"
as_pg() { if [ "$(id -u)" = 0 ]; then su postgres -c "$*"; else bash -c "$*"; fi; }
[ "$(id -u)" = 0 ] && chown postgres "$WORK"
chmod 755 "$WORK"
cleanup() { as_pg "'$BIN/pg_ctl' -D '$WORK/data' -m fast stop" >/dev/null 2>&1 || true; rm -r -- "$WORK"; }
trap cleanup EXIT
as_pg "'$BIN/initdb' -D '$WORK/data' -A trust -U postgres" >/dev/null
as_pg "'$BIN/pg_ctl' -D '$WORK/data' -o '-p $PORT -k $WORK' -l '$WORK/log' -w start" >/dev/null

export PGOPTIONS="-c client_min_messages=warning"
P=(psql -h "$WORK" -p "$PORT" -U postgres -v ON_ERROR_STOP=1 -q)
lulus() { echo "  LULUS: $*"; }
gagal() { echo "  GAGAL: $*" >&2; exit 1; }

build() {  # build <db> <versi-terakhir-atau-kosong>
  "${P[@]}" -d postgres -c "create database $1"
  "${P[@]}" -d "$1" -f "$SUPA/verify/supabase_stub.sql"
  "${P[@]}" -d "$1" -c "create schema supabase_migrations; create table supabase_migrations.schema_migrations(
    version text primary key, statements text[], name text, created_by text, idempotency_key text, rollback text[])"
  for f in "$SUPA"/migrations/*.sql; do
    v="$(basename "$f" | cut -d_ -f1)"
    [ -n "$2" ] && [[ "$v" > "$2" ]] && continue
    "${P[@]}" -d "$1" -1 -f "$f" >/dev/null
    "${P[@]}" -d "$1" -c "insert into supabase_migrations.schema_migrations(version, name) values ('$v', '$(basename "$f" .sql | cut -d_ -f2-)')"
  done
}
sidik_struktur() { "${P[@]}" -d "$1" -At -F '  ' -f "$SUPA/verify/fingerprint.sql"; }
sidik_data() {  # isi semua tabel public tanpa kolom tenant_id, plus pemilik/role yang tersisa
  "${P[@]}" -d "$1" -At -c "do \$\$ declare t text; h text; r text := ''; begin
    for t in select tablename from pg_tables where schemaname = 'public' and tablename <> 'tenants' order by 1 loop
      execute format('select md5(coalesce(string_agg(x, E''\n'' order by x), '''')) from (select (to_jsonb(s) - ''tenant_id'')::text x from public.%I s) q', t) into h;
      r := r || t || ':' || h || ' ';
    end loop; raise notice '%', md5(r); end \$\$" 2>&1 | sed 's/.*NOTICE: *//'
  "${P[@]}" -d "$1" -At -c "select string_agg(distinct pg_get_userbyid(proowner), ',') from pg_proc where pronamespace = 'public'::regnamespace"
}
kirim() {  # kirim <db> <file>: seperti satu kiriman SQL (satu transaksi), cetak keluaran
  PGOPTIONS="-c client_min_messages=notice" "${P[@]}" -d "$1" -1 -At -f "$2" 2>&1 || true
}

echo "1. Database seperti produksi sekarang (s.d. 20261207090000) + data contoh"
# Pembanding: struktur database yang dibangun dari semua migrasi (verify.sh, cluster terpisah)
S_PENUH="$(PGVERIFY_PORT=$((PORT + 1)) bash "$SUPA/verify/verify.sh" | grep -E '^[a-z_]+  [0-9]+  [0-9a-f]{32}$')"
[ -n "$S_PENUH" ] || gagal "sidik pembanding kosong"
build verify 20261207090000
for t in shift_cash_drawer_test employee_advances_test booking_open_slot_test schedule_branch_test; do
  "${P[@]}" -d verify -f "$SUPA/tests/$t.sql" >/dev/null   # dijalankan tanpa dibatalkan = data contoh
done
"${P[@]}" -d verify -c "insert into auth.users values ('00000000-0000-0000-0000-00000000dead', 'nonaktif@t');
  insert into profiles(id, name, email, role, status) values ('00000000-0000-0000-0000-00000000dead', 'Lama', 'nonaktif@t', 'barber', 'inactive')"
"${P[@]}" -d verify -At -c "select 'profil=' || (select count(*) from profiles) || ' transaksi=' || (select count(*) from transactions) || ' booking=' || (select count(*) from appointments)"
S_AWAL="$(sidik_struktur verify)"; D_AWAL="$(sidik_data verify)"
python3 "$HERE/buat_naskah.py" latihan > "$WORK/latihan.sql"
python3 "$HERE/buat_naskah.py" pasang > "$WORK/pasang.sql"
sed "1,/^select set_config('fase1.mode'/s/'latihan', true/'mundur', true/" "$HERE/kembali.sql" > "$WORK/mundur.sql"
grep -q "'mundur', true" "$WORK/mundur.sql" || gagal "naskah mundur tidak terbentuk"

echo "2. Naskah LATIHAN"
out="$(kirim verify "$WORK/latihan.sql")"; echo "$out" | grep -E "LATIHAN|GAGAL|BATAL|ERROR" | sed 's/^/     /'
echo "$out" | grep -q "LATIHAN_BERHASIL" || gagal "latihan tidak berhasil"
[ "$(sidik_struktur verify)" = "$S_AWAL" ] && [ "$(sidik_data verify)" = "$D_AWAL" ] && lulus "latihan tidak mengubah apa pun" || gagal "latihan mengubah database"

echo "3. Naskah PASANG"
out="$(kirim verify "$WORK/pasang.sql")"; echo "$out" | grep -E "FASE1|GAGAL|BATAL|ERROR" | sed 's/^/     /'
echo "$out" | grep -q "^FASE1_TERPASANG|" || gagal "pemasangan gagal"
[ "$(sidik_struktur verify)" = "$S_PENUH" ] && lulus "struktur sama dengan database dari semua migrasi" || {
  diff <(sidik_struktur verify) <(echo "$S_PENUH") >&2; gagal "struktur berbeda"; }
[ "$("${P[@]}" -d verify -At -c "select string_agg(version, ',' order by version) from supabase_migrations.schema_migrations where version > '20261207090000'")" = \
  "$(ls "$SUPA"/migrations | cut -d_ -f1 | awk '$1 > "20261207090000"' | paste -sd,)" ] \
  && lulus "riwayat migrasi lengkap" || gagal "riwayat migrasi berbeda"
for t in "$SUPA"/tests/tenant*_test.sql; do  # tes lain memakai ID yang bentrok dengan data contoh
  { echo "begin;"; cat "$t"; echo "rollback;"; } | "${P[@]}" -d verify >/dev/null 2>"$WORK/err" || { cat "$WORK/err" >&2; gagal "tes $(basename "$t")"; }
done
lulus "$(ls "$SUPA"/tests/tenant*_test.sql | wc -l) tes multi-tenant lulus di database hasil pasang (berisi data contoh)"
out="$(kirim verify "$WORK/pasang.sql")"
echo "$out" | grep -q "BATAL: tabel tenants sudah ada" && lulus "pasang kedua kali ditolak" || gagal "pasang kedua kali tidak ditolak"

echo "4. Naskah MUNDUR"
out="$(kirim verify "$HERE/kembali.sql")"; echo "$out" | grep -E "LATIHAN|GAGAL|BATAL|ERROR" | sed 's/^/     /'
echo "$out" | grep -q "LATIHAN_MUNDUR_BERHASIL" || gagal "latihan mundur tidak berhasil"
"${P[@]}" -d verify -At -c "select 1 from tenants" >/dev/null && lulus "latihan mundur tidak mengubah apa pun"
out="$(kirim verify "$WORK/mundur.sql")"; echo "$out" | grep -E "FASE1|GAGAL|BATAL|ERROR" | sed 's/^/     /'
echo "$out" | grep -q "^FASE1_DIMUNDURKAN" || gagal "mundur gagal"
[ "$(sidik_struktur verify)" = "$S_AWAL" ] && lulus "struktur kembali sama persis" || {
  diff <(echo "$S_AWAL") <(sidik_struktur verify) >&2; gagal "struktur setelah mundur berbeda"; }
[ "$(sidik_data verify)" = "$D_AWAL" ] && lulus "data kembali sama persis" || gagal "data setelah mundur berbeda"
[ "$("${P[@]}" -d verify -At -c "select count(*) from supabase_migrations.schema_migrations where version > '20261207090000'")" = 0 ] \
  && lulus "riwayat migrasi kembali" || gagal "riwayat migrasi tidak kembali"
echo
echo "GLADI RESIK LOKAL: SEMUA LULUS"
