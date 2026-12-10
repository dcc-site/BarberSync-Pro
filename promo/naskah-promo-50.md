# Naskah Narasi – Iklan Promo Diskon 50% (30 detik)

## Teks biasa (tempel langsung ke Voicemaker)

```
Promo spesial! Diskon lima puluh persen!
BarberSync Pro, aplikasi kelola barbershop.
Kasir dan QRIS. Booking online dua puluh empat jam. Gaji dan komisi otomatis. Laporan semua cabang, dari HP.
Harga langganan dipotong setengah! Mulai empat puluh sembilan ribu lima ratus, sebulan.
Tapi ingat, hanya untuk sepuluh pendaftar pertama!
Daftar sekarang, sebelum kehabisan!
```

## Teks dengan jeda (mode SSML / editor Voicemaker)

```
Promo spesial! <break time="200ms"/> Diskon lima puluh persen! <break time="600ms"/>
BarberSync Pro, <break time="150ms"/> aplikasi kelola barbershop. <break time="700ms"/>
Kasir dan QRIS. <break time="500ms"/> Booking online dua puluh empat jam. <break time="400ms"/> Gaji dan komisi otomatis. <break time="400ms"/> Laporan semua cabang, dari HP. <break time="800ms"/>
Harga langganan dipotong setengah! <break time="400ms"/> Mulai empat puluh sembilan ribu lima ratus, sebulan. <break time="1000ms"/>
Tapi ingat, <break time="200ms"/> hanya untuk sepuluh pendaftar pertama! <break time="1200ms"/>
Daftar sekarang, <break time="150ms"/> sebelum kehabisan!
```

Pengaturan: bahasa Indonesian (id-ID), suara bersemangat, kecepatan +10% s.d. +15%.
Target durasi 27–29 detik. Bila "QRIS" atau "HP" terdengar aneh, tulis "kyu-ris" / "ha-pe".

## Patokan waktu adegan

| Detik | Adegan di video | Narasi |
|---|---|---|
| 0–3 | "PROMO TERBATAS" + lingkaran 50% DISKON | Promo spesial! Diskon lima puluh persen! |
| 3–6 | Logo, "Satu aplikasi untuk kelola barbershop" | BarberSync Pro, aplikasi kelola barbershop. |
| 6–8 | Fitur: Kasir & QRIS | Kasir dan QRIS. |
| 8–10 | Fitur: Booking Online | Booking online dua puluh empat jam. |
| 10–12 | Fitur: Gaji & Komisi | Gaji dan komisi otomatis. |
| 12–14 | Fitur: Laporan Cabang | Laporan semua cabang, dari HP. |
| 14–21 | Harga dicoret: Basic 99rb→49.500, Pro 199rb→99.500, Bisnis 349rb→174.500 /bln | Harga langganan dipotong setengah! Mulai empat puluh sembilan ribu lima ratus, sebulan. |
| 21–26 | "Hanya untuk 10 pendaftar pertama!" + 10 kursi | Tapi ingat, hanya untuk sepuluh pendaftar pertama! |
| 26–30 | Logo, "Daftar sekarang!", alamat web, *S&K berlaku | Daftar sekarang, sebelum kehabisan! |

Harga normal diambil dari tabel `plans` (Basic Rp99.000, Pro Rp199.000, Bisnis Rp349.000 per bulan).
