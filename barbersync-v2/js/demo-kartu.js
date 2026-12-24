/* Demo kartu member (/demo-kartu). Semua data hanya ada di halaman ini: tidak ada yang disimpan atau dikirim.
   Satu-satunya permintaan ke server adalah nomor WhatsApp kontak (sama seperti halaman /mulai).
   drawCard() mengikuti drawMemberCard() di app.js; kalau tampilan kartu di aplikasi berubah, samakan di sini. */
(function () {
  var PER = 10000, RATE = 1000; // Rp10.000 = 1 poin; 1 poin = Rp1.000
  var COLORS = [['Biru', '#1D4FCB'], ['Hitam', '#1F2937'], ['Marun', '#8B1E2D'], ['Hijau', '#14653F'], ['Ungu', '#5B2A86'], ['Emas', '#A87408'], ['Krem', '#F0E2C8']];
  var ITEMS = [['Haircut', 50000], ['Hair wash', 15000], ['Shaving', 25000], ['Pomade', 85000]];
  var MONTHS = ['Januari', 'Februari', 'Maret', 'April', 'Mei', 'Juni', 'Juli', 'Agustus', 'September', 'Oktober', 'November', 'Desember'];
  var $ = function (id) { return document.getElementById(id); };
  var S, color = COLORS[0][1], logo = null, seq = 0;

  function rp(n) { return 'Rp' + n.toLocaleString('id-ID'); }
  function shop() { return $('shop').value.trim() || 'Barbershop Anda'; }
  function cust() { return $('cust').value.trim() || 'Nama Pelanggan'; }
  function el(tag, cls, text) { var e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }
  function add(p) { for (var i = 1; i < arguments.length; i++) p.appendChild(arguments[i]); return p; }

  /* ---------- kartu ---------- */
  function hexRgb(h) { return [1, 3, 5].map(function (i) { return parseInt(h.substr(i, 2), 16); }); }
  function lumOf(c) { var v = c.map(function (x) { x /= 255; return x <= 0.03928 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4); }); return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]; }
  function darken(c, k) { return 'rgb(' + c.map(function (x) { return Math.round(x * (1 - k)); }).join(',') + ')'; }
  function fit(ctx, text, maxW, size, weight) {
    var s = size, t = String(text);
    for (;;) { ctx.font = weight + ' ' + s + 'px Poppins, Arial, sans-serif'; if (ctx.measureText(t).width <= maxW || s <= 24) break; s -= 2; }
    if (ctx.measureText(t).width <= maxW) return t;
    while (ctx.measureText(t + '…').width > maxW && t.length > 1) t = t.slice(0, -1);
    return t.replace(/\s+$/, '') + '…';
  }
  function drawCard() {
    var my = ++seq, fonts = document.fonts && document.fonts.load ? Promise.all([document.fonts.load('700 40px Poppins'), document.fonts.load('500 40px Poppins')]).catch(function () {}) : Promise.resolve();
    return fonts.then(function () {
      if (my !== seq) return;
      if (typeof qrcode !== 'function') { $('cardErr').hidden = false; return; }
      var W = 1011, H = 638, cv = $('card'), ctx = cv.getContext('2d');
      var rr = function (x, y, w, h, r) { ctx.beginPath(); ctx.moveTo(x + r, y); ctx.arcTo(x + w, y, x + w, y + h, r); ctx.arcTo(x + w, y + h, x, y + h, r); ctx.arcTo(x, y + h, x, y, r); ctx.arcTo(x, y, x + w, y, r); ctx.closePath(); };
      ctx.clearRect(0, 0, W, H);
      var rgb = hexRgb(color), light = 1.05 / (lumOf(rgb) + 0.05) >= 3;
      rr(0, 0, W, H, 44); ctx.save(); ctx.clip();
      var g = ctx.createLinearGradient(0, 0, W, H);
      g.addColorStop(0, color === '#1D4FCB' ? '#0F2A66' : light ? darken(rgb, 0.45) : color); g.addColorStop(1, light ? color : darken(rgb, 0.12));
      ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
      ctx.fillStyle = 'rgba(255,255,255,' + (light ? 0.07 : 0.25) + ')'; ctx.beginPath(); ctx.arc(W - 40, -20, 340, 0, Math.PI * 2); ctx.fill();
      ctx.fillStyle = 'rgba(255,255,255,' + (light ? 0.05 : 0.2) + ')'; ctx.beginPath(); ctx.arc(120, H + 80, 300, 0, Math.PI * 2); ctx.fill();
      ctx.restore();
      var ink = function (a) { return 'rgba(' + (light ? '255,255,255' : '17,24,39') + ',' + a + ')'; };
      var left = 64, hx = left, tw = 540;
      ctx.textAlign = 'left'; ctx.textBaseline = 'alphabetic';
      if (logo) {
        var ls = 112, k = Math.min((ls - 20) / logo.naturalWidth, (ls - 20) / logo.naturalHeight), lw = logo.naturalWidth * k, lh = logo.naturalHeight * k;
        ctx.fillStyle = '#fff'; rr(left, 52, ls, ls, 24); ctx.fill();
        ctx.drawImage(logo, left + (ls - lw) / 2, 52 + (ls - lh) / 2, lw, lh);
        hx = left + ls + 28; tw = 540 - (ls + 28);
      }
      ctx.fillStyle = ink(0.8);
      if ('letterSpacing' in ctx) ctx.letterSpacing = '6px';
      ctx.fillText(fit(ctx, 'KARTU MEMBER', tw, 26, '500'), hx, 92);
      if ('letterSpacing' in ctx) ctx.letterSpacing = '0px';
      ctx.fillStyle = ink(1); ctx.fillText(fit(ctx, shop(), tw, 46, '700'), hx, logo ? 146 : 160);
      ctx.fillStyle = light && color !== '#A87408' ? '#F6C453' : ink(0.9); ctx.fillRect(left, 190, 90, 6);
      ctx.fillStyle = ink(1); ctx.fillText(fit(ctx, cust(), 540, 56, '700'), left, 440);
      ctx.fillStyle = ink(0.9); ctx.font = '500 32px Poppins, Arial, sans-serif'; ctx.fillText('M-000123', left, 500);
      var d = new Date();
      ctx.font = '500 24px Poppins, Arial, sans-serif'; ctx.fillStyle = ink(0.75); ctx.fillText('Member sejak ' + MONTHS[d.getMonth()] + ' ' + d.getFullYear(), left, 548);
      var qr = qrcode(0, 'M'); qr.addData('BSM|DEMO-000123'); qr.make();
      var n = qr.getModuleCount(), box = 300, mod = Math.floor(box / (n + 8)), qs = mod * n, bx = W - 64 - box, by = 150, o = Math.round((box - qs) / 2);
      ctx.fillStyle = '#fff'; rr(bx, by, box, box, 28); ctx.fill();
      ctx.fillStyle = '#0B1B3F';
      for (var r = 0; r < n; r++) for (var c = 0; c < n; c++) if (qr.isDark(r, c)) ctx.fillRect(bx + o + c * mod, by + o + r * mod, mod, mod);
      ctx.fillStyle = ink(0.85); ctx.textAlign = 'center'; ctx.font = '500 22px Poppins, Arial, sans-serif'; ctx.fillText('Tunjukkan ke kasir', bx + box / 2, by + box + 44);
      copyCard();
    });
  }
  // kartu yang sama ditampilkan di layar scan
  function copyCard() { var m = $('mini'); if (!m) return; var x = m.getContext('2d'); x.clearRect(0, 0, m.width, m.height); x.drawImage($('card'), 0, 0); }

  /* ---------- kasir ---------- */
  function calc() {
    var sub = ITEMS.reduce(function (a, it, i) { return a + (S.cart[i] ? it[1] : 0); }, 0);
    var max = Math.min(S.points, Math.floor(sub / RATE)), used = S.redeem ? max : 0, total = sub - used * RATE;
    return { sub: sub, max: max, used: used, total: total, earned: Math.floor(total / PER) };
  }
  function sum(l, v, cls) { return add(el('div', 'dm-sum ' + (cls || '')), el('span', '', l), el('span', '', v)); }
  function check(id, text, right, on, fn, cls, off) {
    var l = el('label', 'dm-item ' + (cls || '') + (off ? ' off' : '')), i = el('input');
    i.type = 'checkbox'; i.id = id; i.checked = on; i.disabled = !!off;
    i.addEventListener('change', function () { fn(i.checked); draw(); var again = $(id); if (again) again.focus(); });
    return add(l, i, document.createTextNode(text), el('span', '', right));
  }
  function button(text, fn, off) { var b = el('button', 'btn primary', text); b.type = 'button'; b.disabled = !!off; b.addEventListener('click', fn); return b; }
  function who() {
    var a = add(el('div'), el('b', '', cust()), el('span', '', 'M-000123, ' + S.visits + ' kali berkunjung'));
    return add(el('div', 'dm-who'), a, add(el('div', 'dm-pts'), el('b', '', String(S.points)), el('span', '', 'poin')));
  }
  function draw() {
    var p = $('pos'), c = calc(); p.textContent = '';
    if (S.step === 'scan' || S.step === 'scanning') {
      var box = el('div', 'dm-scan' + (S.step === 'scanning' ? ' on' : '')), m = el('canvas'); m.id = 'mini'; m.width = 1011; m.height = 638; m.setAttribute('aria-hidden', 'true');
      add(p, add(box, m, el('i')), button(S.step === 'scanning' ? 'Membaca kartu...' : 'Scan kartu pelanggan', scan, S.step === 'scanning'),
        el('p', 'dm-note', 'Di aplikasi, kasir memakai kamera HP atau laptop. Tidak perlu alat khusus.'));
      copyCard();
    } else if (S.step === 'order') {
      add(p, who());
      ITEMS.forEach(function (it, i) { p.appendChild(check('it' + i, it[0], rp(it[1]), !!S.cart[i], function (v) { S.cart[i] = v; })); });
      add(p, check('redeem', 'Tukar ' + c.max + ' poin', '-' + rp(c.max * RATE), S.redeem && c.max > 0, function (v) { S.redeem = v; }, 'redeem', !c.max));
      if (c.used) add(p, sum('Subtotal', rp(c.sub)), sum('Tukar ' + c.used + ' poin', '-' + rp(c.used * RATE), 'min'));
      add(p, sum('Total', rp(c.total), 'tot'), sum('Poin yang didapat', '+' + c.earned, 'plus'), button('Bayar', pay, !c.sub));
    } else {
      var L = S.last, rc = el('div', 'dm-rc');
      add(p, add(el('div', 'dm-done'), el('p', '', 'Poin ' + cust() + ' sekarang'), el('strong', '', String(S.points)), el('p', '', 'Senilai potongan ' + rp(S.points * RATE))));
      add(rc, sum(L.items, rp(L.sub)));
      if (L.used) rc.appendChild(sum('Poin ditukar', '-' + L.used, 'min'));
      add(rc, sum('Total dibayar', rp(L.total)), sum('Poin didapat', '+' + L.earned));
      add(p, rc, button('Kunjungan berikutnya', function () { S.step = 'scan'; draw(); }));
    }
  }
  function scan() {
    S.step = 'scanning'; draw(); var mine = S;
    setTimeout(function () { if (S !== mine) return; S.step = 'order'; S.cart = { 0: true }; S.redeem = false; draw(); }, 1400);
  }
  function pay() {
    var c = calc(); if (!c.sub) return;
    S.points += c.earned - c.used; S.visits++;
    S.last = { items: ITEMS.filter(function (x, i) { return S.cart[i]; }).map(function (x) { return x[0]; }).join(', '), sub: c.sub, used: c.used, total: c.total, earned: c.earned };
    S.log.unshift({ t: 'Kunjungan ke-' + S.visits, d: S.last.items + ', ' + rp(c.total), up: c.earned, down: c.used, bal: S.points });
    S.step = 'done'; draw(); drawHist();
  }
  function drawHist() {
    var h = $('hist'); h.textContent = '';
    S.log.forEach(function (x) {
      var r = el('div', 'r');
      if (x.up) r.appendChild(el('span', 'up', '+' + x.up));
      if (x.down) r.appendChild(el('span', 'down', (x.up ? '  ' : '') + '-' + x.down));
      if (!x.up && !x.down) r.appendChild(el('span', '', '0'));
      r.style.whiteSpace = 'pre';
      add(h, add(el('div', 'dm-row'), el('b', '', x.t), r, el('small', '', x.d), el('small', 'r', 'Saldo ' + x.bal)));
    });
  }
  function reset() {
    S = { step: 'scan', points: 24, visits: 6, cart: {}, redeem: false, log: [
      { t: 'Kunjungan ke-6', d: 'Haircut, Pomade, Rp135.000', up: 13, down: 0, bal: 24 },
      { t: 'Kunjungan ke-5', d: 'Haircut, Hair wash, Rp65.000', up: 6, down: 0, bal: 11 }] };
    draw(); drawHist();
  }

  /* ---------- pasang ---------- */
  COLORS.forEach(function (x) {
    var b = el('button'); b.type = 'button'; b.title = x[0]; b.setAttribute('aria-label', x[0]); b.style.background = x[1]; b.setAttribute('aria-pressed', String(x[1] === color));
    b.addEventListener('click', function () { color = x[1]; $('colors').querySelectorAll('button').forEach(function (o) { o.setAttribute('aria-pressed', String(o === b)); }); drawCard(); });
    $('colors').appendChild(b);
  });
  $('shop').addEventListener('input', drawCard);
  $('cust').addEventListener('input', function () { drawCard(); draw(); });
  $('logo').addEventListener('change', function () {
    var f = this.files[0], u; this.value = ''; if (!f) return;
    u = URL.createObjectURL(f); var im = new Image();
    im.onload = function () { if (im.naturalWidth) { logo = im; $('logoDel').hidden = false; drawCard(); } };
    im.onerror = function () { URL.revokeObjectURL(u); alert('Gambar tidak bisa dibuka. Pakai file PNG atau JPG.'); };
    im.src = u;
  });
  $('logoBtn').addEventListener('keydown', function (e) { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); $('logo').click(); } });
  $('logoDel').addEventListener('click', function () { logo = null; this.hidden = true; drawCard(); });
  $('dl').addEventListener('click', function () {
    $('card').toBlob(function (b) { if (!b) return; var a = el('a'); a.href = URL.createObjectURL(b); a.download = 'contoh-kartu-member.png'; document.body.appendChild(a); a.click(); a.remove(); setTimeout(function () { URL.revokeObjectURL(a.href); }, 4000); }, 'image/png');
  });
  $('reset').addEventListener('click', reset);
  reset(); drawCard();

  var be = window.BarberSyncBackend;
  if (be) be.callPublic('public_platform_contact', {}).then(function (d) {
    var wa = d && String(d.wa || '').replace(/\D/g, ''); if (!wa) return;
    if (wa.charAt(0) === '0') wa = '62' + wa.slice(1);
    var a = $('wa'); a.target = '_blank'; a.rel = 'noopener';
    a.href = 'https://wa.me/' + wa + '?text=' + encodeURIComponent('Halo, saya sudah mencoba demo kartu member dan ingin mencoba BarberSync Pro gratis 14 hari.');
  }).catch(function () {});
})();
