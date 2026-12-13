# BarberSync-Pro
managemen kasir barbershop

Aplikasi: folder `barbersync-v2/` (data di Supabase).
Hosting: Cloudflare Pages (proyek `barbersync-pro`, folder output `barbersync-v2`) —
setiap perubahan di branch `main` otomatis di-deploy. Branch lain mendapat alamat preview.

Alamat aplikasi: https://barbersync-pro.pages.dev
Link booking pelanggan: https://barbersync-pro.pages.dev/booking

## Komunikasi ke backend

Semua komunikasi halaman ke backend (login/sesi, fungsi database, Edge Function) ada di
`barbersync-v2/js/backend.js` (`window.BarberSyncBackend`). `app.js`, `booking.js`, dan
`landing.js` tidak memanggil Supabase langsung. Bila pindah ke backend lain, ganti isi
`backend.js` (dan alamat di `config.js`) dengan API yang sama; struktur database ada di
`supabase/migrations`.
