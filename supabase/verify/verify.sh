#!/usr/bin/env bash
# Bangun ulang database dari supabase/migrations di PostgreSQL lokal (sementara),
# lalu cetak sidik jari strukturnya untuk dibandingkan dengan database Supabase.
#
# Pemakaian:  bash supabase/verify/verify.sh
# Butuh:      PostgreSQL 15+ (initdb, pg_ctl, psql). Jika dijalankan sebagai root,
#             server dijalankan sebagai user "postgres".
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MIGRATIONS="$HERE/../migrations"
PORT="${PGVERIFY_PORT:-55439}"
WORK="$(mktemp -d /var/tmp/barbersync-verify.XXXXXX)"
BIN="$(dirname "$(command -v pg_ctl 2>/dev/null || ls -d /usr/lib/postgresql/*/bin/pg_ctl | tail -1)")"

as_pg() { if [ "$(id -u)" = 0 ]; then su postgres -c "$*"; else bash -c "$*"; fi; }

[ "$(id -u)" = 0 ] && chown postgres "$WORK"
chmod 755 "$WORK"
cleanup() {
  as_pg "'$BIN/pg_ctl' -D '$WORK/data' -m fast stop" >/dev/null 2>&1 || true
  rm -r -- "$WORK"
}
trap cleanup EXIT

as_pg "'$BIN/initdb' -D '$WORK/data' -A trust -U postgres" >/dev/null
as_pg "'$BIN/pg_ctl' -D '$WORK/data' -o '-p $PORT -k $WORK' -l '$WORK/log' -w start" >/dev/null

export PGOPTIONS="-c client_min_messages=warning"
PSQL=(psql -h "$WORK" -p "$PORT" -U postgres -v ON_ERROR_STOP=1 -q)
"${PSQL[@]}" -d postgres -c "create database verify"
"${PSQL[@]}" -d verify -f "$HERE/supabase_stub.sql"

for f in "$MIGRATIONS"/*.sql; do
  if ! "${PSQL[@]}" -d verify -1 -f "$f" >/dev/null; then
    echo "GAGAL menjalankan migrasi: $(basename "$f")" >&2
    exit 1
  fi
done
echo "Semua migrasi ($(ls "$MIGRATIONS"/*.sql | wc -l)) berhasil dijalankan."
echo
"${PSQL[@]}" -d verify -At -F '  ' -f "$HERE/fingerprint.sql"

# Tes skenario (supabase/tests/*.sql). Tiap file dijalankan di dalam transaksi
# yang dibatalkan di akhir, sehingga data uji tidak tersisa.
TESTS="$HERE/../tests"
if ls "$TESTS"/*.sql >/dev/null 2>&1; then
  echo
  for t in "$TESTS"/*.sql; do
    if ! { echo "begin;"; cat "$t"; echo "rollback;"; } | PGOPTIONS="-c client_min_messages=notice" "${PSQL[@]}" -d verify 2>&1 | sed 's/^psql:[^ ]* NOTICE:  /  /'; then
      echo "TES GAGAL: $(basename "$t")" >&2
      exit 1
    fi
  done
fi
