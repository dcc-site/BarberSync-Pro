#!/usr/bin/env bash
# Uji migrasi bakpao di PostgreSQL lokal sementara (memakai tiruan lingkungan Supabase
# dari ../supabase/verify/supabase_stub.sql), lalu jalankan tes SQL di supabase/tests.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STUB="$HERE/../supabase/verify/supabase_stub.sql"
PORT="${PGVERIFY_PORT:-55440}"
WORK="$(mktemp -d /var/tmp/bakpao-verify.XXXXXX)"
BIN="$(dirname "$(command -v pg_ctl 2>/dev/null || ls -d /usr/lib/postgresql/*/bin/pg_ctl | tail -1)")"
as_pg() { if [ "$(id -u)" = 0 ]; then su postgres -c "$*"; else bash -c "$*"; fi; }
[ "$(id -u)" = 0 ] && chown postgres "$WORK"
chmod 755 "$WORK"
cleanup() { as_pg "'$BIN/pg_ctl' -D '$WORK/data' -m fast stop" >/dev/null 2>&1 || true; rm -r -- "$WORK"; }
trap cleanup EXIT
as_pg "'$BIN/initdb' -D '$WORK/data' -A trust -U postgres" >/dev/null
as_pg "'$BIN/pg_ctl' -D '$WORK/data' -o '-p $PORT -k $WORK' -l '$WORK/log' -w start" >/dev/null
export PGOPTIONS="-c client_min_messages=warning"
PSQL=(psql -h "$WORK" -p "$PORT" -U postgres -v ON_ERROR_STOP=1 -q)
"${PSQL[@]}" -d postgres -c "create database verify"
"${PSQL[@]}" -d verify -f "$STUB"
for f in "$HERE"/supabase/migrations/*.sql; do "${PSQL[@]}" -d verify -1 -f "$f" >/dev/null; done
echo "Migrasi berhasil."
for f in "$HERE"/supabase/tests/*.sql; do
  "${PSQL[@]}" -d verify -f "$f"
done
echo "Tes SQL lulus."
