#!/usr/bin/env python3
"""Menyusun naskah SQL pemasangan Fase 1 ke produksi.

Pemakaian:
    python3 supabase/rollout/fase1/buat_naskah.py latihan > latihan.sql   # selalu dibatalkan
    python3 supabase/rollout/fase1/buat_naskah.py pasang  > pasang.sql    # benar-benar dipasang

Isi migrasi diambil apa adanya dari supabase/migrations, dan dicatat di
supabase_migrations.schema_migrations dengan versi dan isi yang sama seperti di staging.
Naskah dikirim sebagai satu kiriman SQL (berlaku semua atau tidak sama sekali).
"""
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
MIGRATIONS = HERE.parent.parent / "migrations"
VERSI = ["20261209233308", "20261209233456", "20261210001109", "20261210002526",
         "20261210003347", "20261210004126", "20261210004633"]
TAG = "$fase1_mig$"


def main() -> None:
    if len(sys.argv) != 2 or sys.argv[1] not in ("latihan", "pasang"):
        sys.exit("pakai: buat_naskah.py latihan|pasang")
    mode = sys.argv[1]
    sidik = (HERE / "sidik.sql").read_text()
    out = [
        f"-- Naskah Fase 1, mode {mode.upper()} (dibuat oleh buat_naskah.py; jangan diedit).",
        f"select set_config('fase1.mode', '{mode}', true);",
        (HERE / "awal.sql").read_text(),
        sidik.replace("__TAHAP__", "sebelum"),
    ]
    for v in VERSI:
        [f] = MIGRATIONS.glob(f"{v}_*.sql")
        isi = f.read_text()
        if TAG in isi:
            sys.exit(f"{f.name} memuat {TAG}")
        nama = f.stem.split("_", 1)[1]
        out.append(f"-- ===== migrasi {f.name} =====\n{isi}")
        out.append(
            "insert into supabase_migrations.schema_migrations(version, name, statements)\n"
            f"values ('{v}', '{nama}', array[{TAG}{isi}{TAG}]);\n"
        )
    out.append(sidik.replace("__TAHAP__", "sesudah"))
    out.append((HERE / "akhir.sql").read_text())
    sys.stdout.write("\n".join(out))


if __name__ == "__main__":
    main()
