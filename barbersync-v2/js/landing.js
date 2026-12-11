/* Halaman /mulai (landing page). Harga paket dan tombol WhatsApp.
   Nomor WhatsApp tidak ditulis di kode: diambil dari database lewat
   public_platform_contact() (platform_settings.contact_wa). */
(function () {
  var D = 0.5; // diskon 50% untuk 10 toko pertama
  var plans = [
    { name: 'Basic', for: 'Untuk barbershop yang baru mulai', price: 99000, lim: ['1 cabang', 'Sampai 3 staf'],
      feats: ['Kasir cepat, tunai dan QRIS', 'Struk cetak atau kirim lewat WhatsApp', 'Data pelanggan dan riwayat kunjungan', 'Gaji dan komisi barber terhitung otomatis', 'Shift dan laci kas per kasir', 'Laporan penjualan, komisi, dan gaji'] },
    { name: 'Pro', top: true, for: 'Untuk barbershop yang ramai pelanggan', price: 179900, lim: ['2 cabang', 'Sampai 10 staf'], plus: 'Semua di Basic, ditambah:',
      feats: ['Link booking online untuk pelanggan', 'Antrean walk-in dan jadwal kerja barber', 'Bon karyawan', 'Catatan pengeluaran toko', 'Poin pelanggan', 'Laporan gabungan dan per cabang'] },
    { name: 'Bisnis', for: 'Untuk jaringan barbershop', price: 349000, lim: ['Sampai 5 cabang', 'Sampai 25 staf'], plus: 'Semua di Pro, ditambah:',
      feats: ['Sampai 5 cabang dari satu akun', 'Sampai 25 staf untuk semua cabang', 'Hak akses per jabatan untuk manager dan kasir'] }
  ];
  var tick = '<svg viewBox="0 0 20 20" aria-hidden="true"><path d="m4.5 10.3 3.5 3.5 7.5-8" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  var waNumber = '';
  var yearly = false;

  // Harga tahunan normal: bila tidak ditulis, 10x harga bulanan.
  function yearPrice(p) { return p.year || p.price * 10; }
  function rp(n) { return 'Rp' + Math.round(n).toLocaleString('id-ID'); }
  // Format data pendaftaran yang ikut terkirim di pesan WhatsApp, sesuai kolom formulir
  // "Daftarkan Toko Baru". Calon pelanggan tinggal mengisi di belakang tanda titik dua.
  var FORM_DAFTAR = '\n\nBerikut data untuk pendaftaran toko saya:\n\n' +
    '*DATA TOKO*\n' +
    '1. Nama toko: \n' +
    '2. Nomor WhatsApp toko: \n' +
    '3. Alamat toko: \n' +
    '4. Nama cabang pertama (boleh kosong): \n\n' +
    '*DATA PEMILIK*\n' +
    '5. Nama pemilik: \n' +
    '6. Email pemilik (untuk masuk aplikasi): \n\n' +
    '*LINK BOOKING (boleh kosong)*\n' +
    '7. Nama link booking, contoh gentlemen-barbershop: ';
  function waLink(text) { return waNumber ? 'https://wa.me/' + waNumber + '?text=' + encodeURIComponent(text + FORM_DAFTAR) : '#daftar'; }

  function applyWa() {
    var links = document.querySelectorAll('[data-wa]');
    for (var i = 0; i < links.length; i++) {
      links[i].href = waLink(links[i].getAttribute('data-wa'));
      if (waNumber) { links[i].target = '_blank'; links[i].rel = 'noopener'; }
    }
  }

  function drawPlans() {
    var grid = document.getElementById('plans');
    if (!grid) return;
    grid.innerHTML = plans.map(function (p) {
      var normal = yearly ? yearPrice(p) : p.price;
      var msg = 'Halo, saya ingin coba gratis 14 hari BarberSync Pro, paket ' + p.name + ' (' + (yearly ? 'tahunan' : 'bulanan') + ').';
      return '<article class="plan' + (p.top ? ' top' : '') + '">' +
        (p.top ? '<span class="tag">Paling populer</span>' : '') +
        '<h3>' + p.name + '</h3><p class="for">' + p.for + '</p>' +
        '<div class="was">Normal <s>' + rp(normal) + '</s><span class="disc">&minus;50%</span></div>' +
        '<div><span class="price" data-v="' + (normal * D) + '">' + rp(normal * D) + '</span> <span class="per">/ ' + (yearly ? 'tahun' : 'bulan') + '</span></div>' +
        '<p class="eq">' + (yearly ? 'Setara ' + rp(yearPrice(p) / 12 * D) + ' per bulan' : 'Harga khusus 10 toko pertama') + '</p>' +
        '<div class="limits">' + p.lim.map(function (l) { return '<span>' + l + '</span>'; }).join('') + '</div>' +
        '<ul>' + (p.plus ? '<li class="plus">' + p.plus + '</li>' : '') +
        p.feats.map(function (f) { return '<li>' + tick + '<span>' + f + '</span></li>'; }).join('') + '</ul>' +
        '<a class="btn ' + (p.top ? 'primary' : 'outline') + '" data-wa="' + msg.replace(/"/g, '&quot;') + '" href="#daftar">Coba gratis 14 hari</a>' +
        '</article>';
    }).join('');
    applyWa();
  }

  var reduceMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // Angka harga "berjalan" dari harga lama ke harga baru saat ganti bulanan/tahunan.
  function countPrices(from) {
    var els = document.querySelectorAll('#plans .price');
    if (reduceMotion || !window.requestAnimationFrame) return;
    var t0 = null, dur = 550;
    var to = Array.prototype.map.call(els, function (el) { return Number(el.getAttribute('data-v')); });
    function step(ts) {
      if (t0 === null) t0 = ts;
      var k = Math.min(1, (ts - t0) / dur), e = 1 - Math.pow(1 - k, 3);
      for (var i = 0; i < els.length; i++) els[i].textContent = rp(from[i] + (to[i] - from[i]) * e);
      if (k < 1) requestAnimationFrame(step);
    }
    requestAnimationFrame(step);
  }

  function setYearly(y) {
    if (yearly === y) return;
    var from = Array.prototype.map.call(document.querySelectorAll('#plans .price'), function (el) { return Number(el.getAttribute('data-v')); });
    yearly = y;
    document.getElementById('bm').setAttribute('aria-pressed', String(!y));
    document.getElementById('by').setAttribute('aria-pressed', String(y));
    drawPlans();
    var grid = document.getElementById('plans');
    grid.classList.remove('swap'); void grid.offsetWidth; grid.classList.add('swap');
    countPrices(from);
  }

  // Bagian halaman muncul perlahan saat digulir ke layar.
  function setupReveal() {
    if (reduceMotion || !('IntersectionObserver' in window)) return;
    var groups = ['.sec', '.sub', '.toggle', '.why', '.feat-text', '.feat figure', '.steps li', '.plan', '.box', 'details', '.final .wrap'];
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (en) {
        if (!en.isIntersecting) return;
        var el = en.target;
        el.classList.add('in'); io.unobserve(el);
        // Setelah selesai muncul, kembalikan ke keadaan biasa agar efek hover tidak tertunda.
        setTimeout(function () { el.classList.remove('reveal', 'in'); el.style.transitionDelay = ''; }, 1400);
      });
    }, { rootMargin: '0px 0px -8% 0px', threshold: 0.12 });
    groups.forEach(function (sel) {
      var els = document.querySelectorAll(sel);
      for (var i = 0; i < els.length; i++) {
        var el = els[i];
        if (el.closest('.hero')) continue;
        var idx = Array.prototype.indexOf.call(el.parentNode.children, el);
        el.classList.add('reveal');
        if (/why|steps|plan|box|details/.test(sel)) el.style.transitionDelay = Math.min(idx, 5) * 90 + 'ms';
        io.observe(el);
      }
    });
  }

  function setupHeader() {
    var top = document.querySelector('.top');
    if (!top) return;
    var on = function () { top.classList.toggle('scrolled', window.scrollY > 8); };
    window.addEventListener('scroll', on, { passive: true });
    on();
  }

  function loadContact() {
    var cfg = window.BARBERSYNC_CONFIG;
    if (!cfg || !window.fetch) return;
    fetch(cfg.SUPABASE_URL + '/rest/v1/rpc/public_platform_contact', {
      method: 'POST',
      headers: { apikey: cfg.SUPABASE_ANON_KEY, Authorization: 'Bearer ' + cfg.SUPABASE_ANON_KEY, 'Content-Type': 'application/json' },
      body: '{}'
    }).then(function (r) { return r.ok ? r.json() : null; }).then(function (d) {
      var wa = d && String(d.wa || '').replace(/\D/g, '');
      if (!wa) return;
      if (wa.charAt(0) === '0') wa = '62' + wa.slice(1);
      waNumber = wa;
      applyWa();
      var t = document.getElementById('waText');
      if (t) {
        var local = '0' + wa.slice(2);
        t.textContent = 'WhatsApp: ' + local.replace(/^(\d{4})(\d{4})(\d+)$/, '$1-$2-$3');
        t.hidden = false;
      }
    }).catch(function () {});
  }

  document.addEventListener('DOMContentLoaded', function () {
    document.getElementById('bm').addEventListener('click', function () { setYearly(false); });
    document.getElementById('by').addEventListener('click', function () { setYearly(true); });
    var yr = document.getElementById('yr');
    if (yr) yr.textContent = new Date().getFullYear();
    drawPlans();
    setupReveal();
    setupHeader();
    loadContact();
  });
})();
