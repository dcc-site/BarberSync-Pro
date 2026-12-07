# BarberSync-Pro
managemen kasir barbershop

Aplikasi: folder `barbersync-v2/` (data di Supabase).
Hosting: Cloudflare Pages (proyek `barbersync-pro`, folder output `barbersync-v2`) —
setiap perubahan di branch `main` otomatis di-deploy. Branch lain mendapat alamat preview.

Alamat aplikasi: https://barbersync-pro.pages.dev
Link booking pelanggan: https://barbersync-pro.pages.dev/booking

---
Folder `bakpao/`: aplikasi terpisah — Bakpao Kasir (PWA offline-first, React + Dexie + Supabase).
Lihat [`bakpao/README.md`](bakpao/README.md). Tidak ikut deploy BarberSync.
