# Pindah dari Netlify ke Cloudflare

Aplikasi ini statis (HTML, manifest, service worker, ikon), jadi bisa langsung
dihosting gratis di **Cloudflare Workers (static assets)**. Konfigurasinya sudah
ada di folder ini:

| File | Fungsi |
| --- | --- |
| `wrangler.jsonc` | Konfigurasi Cloudflare (nama proyek: `barbersync-pro`) |
| `.assetsignore` | File server/konfigurasi yang **tidak** ikut dipublikasikan (`server.js`, `package.json`, dll.) |
| `_headers` | `sw.js` tanpa cache, tipe `manifest.webmanifest` yang benar |
| `_redirects` | `/.well-known/*` → folder `well-known/` (untuk Play Store / assetlinks.json) |

## Cara A — Hubungkan ke GitHub (disarankan, deploy otomatis tiap push)

1. Login ke https://dash.cloudflare.com → **Workers & Pages** → **Create** →
   **Import a repository**.
2. Pilih repo `BarberSync-Pro`.
3. Isi pengaturan:
   - **Project name**: `barbersync-pro`
   - **Root directory / Path**: `barbersync-pro-sistem-manajemen-barbersh-pwa`
   - **Build command**: *(kosongkan)*
   - **Deploy command**: `npx wrangler deploy`
4. Klik **Deploy**. Alamatnya akan seperti
   `https://barbersync-pro.<akun-kamu>.workers.dev`.

## Cara B — Dari komputer (sekali deploy)

```bash
cd barbersync-pro-sistem-manajemen-barbersh-pwa
npx wrangler login
npm run deploy:cloudflare
```

Coba lokal dulu: `npm run dev:cloudflare` → buka http://localhost:8787

## Setelah online

1. Buka alamat Cloudflare-nya, cek aplikasi tampil normal.
2. Cek `https://alamat-baru/sw.js` dan `https://alamat-baru/manifest.webmanifest`
   bisa dibuka.
3. **Pasang ulang aplikasi di HP** dari alamat baru (PWA terikat ke alamatnya).
   Hapus ikon lama dari `barbersyncpro-v2.netlify.app`.
4. Kalau sudah punya aplikasi di Play Store (PWABuilder/TWA), buat ulang paket
   Android dengan alamat baru dan taruh `assetlinks.json` baru di `well-known/`.
5. (Opsional) Domain sendiri: Workers & Pages → `barbersync-pro` → **Settings** →
   **Domains & Routes** → **Add** → Custom domain.
6. Setelah semua beres, situs Netlify (`barbersyncpro-v2`) boleh dihapus dari
   dashboard Netlify → Project configuration → Delete project.

Data tetap di Google (Apps Script + Google Sheets) — tidak ada yang perlu
dipindahkan selain bingkai ini.
