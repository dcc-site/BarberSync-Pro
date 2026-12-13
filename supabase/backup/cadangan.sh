#!/usr/bin/env bash
# Cadangan manual database BarberSync Pro (untuk paket Supabase Free yang tidak punya cadangan otomatis).
#
# Cara pakai:
#   1. Pasang PostgreSQL client (pg_dump). Di Windows: pasang PostgreSQL dari postgresql.org
#      (pilih komponen "Command Line Tools"). Di Mac: brew install libpq.
#   2. Ambil alamat koneksi dari Supabase: Project Settings > Database > Connection string
#      (pilih mode "Session pooler" atau "Direct connection", lalu ganti [YOUR-PASSWORD] dengan password database).
#   3. Jalankan dengan alamat itu lewat variabel lingkungan, JANGAN ditulis di file ini:
#        SUPABASE_DB_URL='postgresql://...' ./cadangan.sh
#      (Windows: jalankan lewat Git Bash atau WSL.)
#
# Hasil cadangan disimpan di luar repositori, default ke folder "bs-cadangan" di folder home.
# Ubah lewat variabel CADANGAN_DIR bila perlu. File hasil berisi data semua toko dan akun login:
# simpan di tempat yang aman dan jangan dibagikan.

set -euo pipefail

if [ -z "${SUPABASE_DB_URL:-}" ]; then
  echo "SUPABASE_DB_URL belum diisi. Lihat petunjuk di bagian atas file ini." >&2
  exit 1
fi

DIR="${CADANGAN_DIR:-$HOME/bs-cadangan}"
SIMPAN="${CADANGAN_SIMPAN:-30}"   # berapa banyak cadangan yang disimpan
mkdir -p "$DIR"

STAMP="$(date +%Y%m%d-%H%M%S)"
FILE="$DIR/barbersync-$STAMP.dump"

# Format kustom (-Fc) terkompresi. Mencakup skema public (data toko) dan auth (akun login).
pg_dump --format=custom --no-owner --no-privileges \
  --schema=public --schema=auth --schema=supabase_migrations \
  --file="$FILE" "$SUPABASE_DB_URL"

# Pemeriksaan cepat: file harus bisa dibaca ulang oleh pg_restore.
pg_restore --list "$FILE" > /dev/null

echo "Cadangan berhasil: $FILE ($(du -h "$FILE" | cut -f1))"

# Hapus cadangan lama, sisakan yang terbaru sejumlah SIMPAN.
ls -1t "$DIR"/barbersync-*.dump 2>/dev/null | tail -n +"$((SIMPAN + 1))" | while read -r lama; do
  rm -f "$lama"
  echo "Dihapus cadangan lama: $lama"
done
