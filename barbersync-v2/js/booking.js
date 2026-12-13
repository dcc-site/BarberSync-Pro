(function () {
  'use strict';
  var CFG = window.BARBERSYNC_CONFIG || {};
  var URL_BASE = String(CFG.SUPABASE_URL || '').trim().replace(/\/+$/, '');
  var KEY = String(CFG.SUPABASE_ANON_KEY || '').trim();
  // Toko tujuan dari link /booking?toko=<slug> (link pendek /t/<slug> diteruskan ke sini oleh
  // _redirects). Tanpa ?toko= -> toko utama (link lama).
  // null = format slug tidak valid.
  var TOKO = (function () {
    var v = '';
    try { v = new URLSearchParams(location.search).get('toko') || ''; } catch (e) { v = ''; }
    v = v.trim().toLowerCase();
    if (!v) return '';
    return /^[a-z0-9]+(-[a-z0-9]+)*$/.test(v) && v.length <= 40 ? v : null;
  })();
  var DAYS = ['Min', 'Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab'];
  var MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun', 'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des'];

  var opts = null;
  var state = { service: null, branch: null, barber: null, date: null, time: null };
  var slotReq = 0, barberReq = 0;
  var dayBarbers = null; // barber yang bertugas pada tanggal (dan cabang) terpilih

  function $(id) { return document.getElementById(id); }
  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }
  function rupiah(n) { return 'Rp ' + Number(n || 0).toLocaleString('id-ID'); }
  function has(v) { return v != null && v !== ''; }
  function normPhone(p) {
    var v = String(p || '').replace(/[^0-9]/g, '');
    if (v.charAt(0) === '0') v = '62' + v.slice(1);
    return v;
  }
  function parseDate(s) { var p = s.split('-'); return new Date(Date.UTC(+p[0], +p[1] - 1, +p[2])); }
  function fmtDate(s) {
    var d = parseDate(s);
    return DAYS[d.getUTCDay()] + ', ' + d.getUTCDate() + ' ' + MONTHS[d.getUTCMonth()] + ' ' + d.getUTCFullYear();
  }
  function addDays(s, n) { var d = parseDate(s); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); }

  function rpc(name, args) {
    var headers = { 'Content-Type': 'application/json', apikey: KEY, Authorization: 'Bearer ' + KEY };
    if (TOKO) headers['X-Barbersync-Toko'] = TOKO; // database memilih toko dari header ini
    return fetch(URL_BASE + '/rest/v1/rpc/' + name, {
      method: 'POST',
      headers: headers,
      body: JSON.stringify(args || {})
    }).then(function (res) {
      return res.json().catch(function () { return null; }).then(function (body) {
        if (!res.ok) throw new Error((body && body.message) || 'Terjadi kesalahan (' + res.status + ').');
        return body;
      });
    });
  }

  function fatal(msg) {
    $('loading').classList.add('hidden');
    $('form').classList.add('hidden');
    var f = $('fatal');
    f.innerHTML = '<div class="msg err" style="margin:0;">' + esc(msg) + '</div>';
    f.classList.remove('hidden');
  }

  function svcPrice(s) { return has(s.booking_price) ? Number(s.booking_price) : Number(s.price); }
  // DP (uang muka) mengikuti pengaturan toko; server tetap menghitung ulang saat booking dikirim.
  function dpFor(price) {
    var d = opts && opts.dp;
    if (!d || !d.enabled || !(price > 0)) return 0;
    var v = Number(d.high_price) > 0 && Number(d.high_percent) > 0 && price >= Number(d.high_price)
      ? Math.ceil(price * Number(d.high_percent) / 100 / 1000) * 1000
      : Number(d.amount || 0);
    return Math.max(0, Math.min(v, price));
  }
  function svcDur(s) { return has(s.booking_duration_minutes) ? Number(s.booking_duration_minutes) : Number(s.duration_minutes || 30); }

  function renderServices() {
    $('services').innerHTML = opts.services.map(function (s) {
      var p = svcPrice(s);
      var priceHtml = (has(s.booking_price) && Number(s.booking_price) < Number(s.price) ? '<s>' + rupiah(s.price) + '</s>' : '') +
        '<span class="price">' + rupiah(p) + '</span>';
      return '<button type="button" class="opt' + (state.service && state.service.id === s.id ? ' sel' : '') + '" data-id="' + esc(s.id) + '">' +
        '<b>' + esc(s.name) + '</b><span>' + priceHtml + ' &middot; ' + svcDur(s) + ' menit' + (s.category ? ' &middot; ' + esc(s.category) : '') + '</span></button>';
    }).join('') || '<div class="muted">Belum ada layanan yang tersedia.</div>';
  }

  function useBranches() { return opts.branches.length > 0; }

  function renderBranches() {
    $('branches').innerHTML = opts.branches.map(function (b) {
      return '<button type="button" class="opt' + (state.branch && state.branch.id === b.id ? ' sel' : '') + '" data-id="' + esc(b.id) + '">' +
        '<b>' + esc(b.name) + '</b>' + (b.address ? '<span>' + esc(b.address) + '</span>' : '') + '</button>';
    }).join('');
  }

  // nomor langkah mengikuti bagian yang tampil
  function renumber() {
    var n = 0;
    Array.prototype.forEach.call(document.querySelectorAll('#form > section'), function (sec) {
      var num = sec.querySelector('.num');
      if (num && !sec.classList.contains('hidden')) num.textContent = ++n;
    });
  }

  function renderBarbers() {
    var box = $('barbers');
    if (useBranches() && !state.branch) { box.innerHTML = '<div class="muted">Pilih cabang terlebih dahulu.</div>'; return; }
    if (!state.date) { box.innerHTML = '<div class="muted">Pilih tanggal untuk melihat barber yang menerima booking.</div>'; return; }
    if (dayBarbers === null) { box.innerHTML = '<div class="muted">Memuat barber...</div>'; return; }
    var anyOpen = dayBarbers.some(barberOpen);
    box.innerHTML = (dayBarbers.length && !anyOpen
      ? '<div class="muted" style="grid-column:1/-1;">Belum ada barber yang membuka slot booking pada tanggal ini. Silakan pilih tanggal lain.</div>' : '') +
      dayBarbers.map(function (b) {
      var open = barberOpen(b);
      var why = b.status === 'off' ? 'Libur' : 'Belum membuka slot booking';
      return '<button type="button" class="opt' + (open ? '' : ' closed') + (state.barber && state.barber.id === b.id ? ' sel' : '') + '" data-id="' + esc(b.id) + '"' +
        (open ? '' : ' aria-disabled="true" title="' + why + '"') + '>' +
        '<b>' + esc(b.name) + '</b>' + (b.specialty ? '<span>' + esc(b.specialty) + '</span>' : '') +
        (open ? '' : '<span class="tag">' + why + '</span>') + '</button>';
    }).join('') || '<div class="muted">Tidak ada barber yang bertugas' + (state.branch ? ' di ' + esc(state.branch.name) : '') + ' pada tanggal ini. Silakan pilih tanggal' + (useBranches() && opts.branches.length > 1 ? ' atau cabang' : '') + ' lain.</div>';
  }

  function barberOpen(b) { return b.open !== false; } // server lama tanpa status: dianggap buka

  function loadBarbers() {
    dayBarbers = null;
    renderBarbers();
    if ((useBranches() && !state.branch) || !state.date) { state.barber = null; loadSlots(); return; }
    var my = ++barberReq;
    rpc('public_day_barbers', { p_date: state.date, p_branch: state.branch ? state.branch.id : null }).then(function (list) {
      return list;
    }, function () {
      return opts.barbers; // server lama: tampilkan semua barber
    }).then(function (list) {
      if (my !== barberReq) return;
      dayBarbers = list || [];
      if (state.barber && !dayBarbers.some(function (b) { return b.id === state.barber.id && barberOpen(b); })) state.barber = null;
      renderBarbers();
      loadSlots();
    });
  }

  function renderDates() {
    var html = '';
    var max = Number(opts.max_days || 30);
    for (var i = 0; i <= max; i++) {
      var ds = addDays(opts.today, i);
      var d = parseDate(ds);
      html += '<button type="button" class="opt date' + (state.date === ds ? ' sel' : '') + '" data-date="' + ds + '">' +
        '<span>' + (i === 0 ? 'Hari ini' : (i === 1 ? 'Besok' : DAYS[d.getUTCDay()])) + '</span><b>' + d.getUTCDate() + '</b><span>' + MONTHS[d.getUTCMonth()] + '</span></button>';
    }
    $('dates').innerHTML = html;
  }

  function loadSlots() {
    state.time = null;
    var box = $('slots'), info = $('slotInfo');
    box.innerHTML = '';
    if (!state.service || !state.barber || !state.date) {
      info.textContent = 'Pilih layanan, ' + (useBranches() ? 'cabang, ' : '') + 'tanggal, dan barber untuk melihat jam yang tersedia.';
      updateSummary();
      return;
    }
    info.textContent = 'Memuat jam tersedia...';
    var my = ++slotReq;
    var args = { p_barber_id: state.barber.id, p_date: state.date, p_service_id: state.service.id };
    Promise.all([rpc('public_barber_slots', args), rpc('public_slot_info', args)]).then(function (r) {
      if (my !== slotReq) return;
      var slots = r[0] || [], meta = r[1] || {};
      if (meta.full) {
        info.textContent = 'Kuota booking ' + state.barber.name + ' pada tanggal ini sudah penuh. Silakan pilih tanggal lain.';
        return;
      }
      if (!slots.length) {
        info.textContent = state.barber.name + ' belum membuka jadwal booking pada tanggal ini. Silakan pilih tanggal atau barber lain.';
        return;
      }
      var free = slots.filter(function (s) { return s.ok; }).length;
      info.textContent = free
        ? free + ' jam tersedia' + (meta.remaining != null ? ' · sisa kuota hari ini: ' + meta.remaining : '') + '.'
        : 'Semua jam pada tanggal ini sudah terisi. Silakan pilih tanggal lain.';
      box.innerHTML = slots.map(function (s) {
        return '<button type="button" class="opt slot" data-time="' + esc(s.t) + '"' + (s.ok ? '' : ' disabled') + '>' + esc(s.t) + '</button>';
      }).join('');
      updateSummary();
    }).catch(function (e) {
      if (my !== slotReq) return;
      info.textContent = 'Gagal memuat jam: ' + e.message;
    });
  }

  function updateSummary() {
    var s = state;
    var ready = s.service && s.barber && s.date && s.time && (!useBranches() || s.branch);
    $('summary').innerHTML = ready
      ? '<div><b>Layanan</b> ' + esc(s.service.name) + ' (' + rupiah(svcPrice(s.service)) + ')</div>' +
        (s.branch ? '<div><b>Cabang</b> ' + esc(s.branch.name) + '</div>' : '') +
        '<div><b>Barber</b> ' + esc(s.barber.name) + '</div>' +
        '<div><b>Jadwal</b> ' + esc(fmtDate(s.date)) + ', pukul ' + esc(s.time) + '</div>' +
        (dpFor(svcPrice(s.service)) > 0
          ? '<div><b>DP</b> <span class="dp-amt">' + rupiah(dpFor(svcPrice(s.service))) + '</span> <span class="muted">dibayar setelah booking, dipotong dari tagihan</span></div>'
          : '')
      : 'Lengkapi pilihan layanan, ' + (useBranches() ? 'cabang, ' : '') + 'tanggal, barber, dan jam.';
    $('summary').classList.toggle('muted', !ready);
    $('submitBtn').disabled = !ready;
  }

  function select(container, el) {
    Array.prototype.forEach.call(container.querySelectorAll('.opt.sel'), function (x) { x.classList.remove('sel'); });
    el.classList.add('sel');
  }

  function showError(msg) {
    var m = $('formMsg');
    m.textContent = msg;
    m.classList.toggle('hidden', !msg);
  }

  $('services').addEventListener('click', function (e) {
    var el = e.target.closest('.opt'); if (!el) return;
    state.service = opts.services.find(function (s) { return s.id === el.dataset.id; });
    select(this, el); showError(''); loadSlots();
  });
  $('branches').addEventListener('click', function (e) {
    var el = e.target.closest('.opt'); if (!el) return;
    state.branch = opts.branches.find(function (b) { return b.id === el.dataset.id; });
    select(this, el); showError(''); loadBarbers();
  });
  $('barbers').addEventListener('click', function (e) {
    var el = e.target.closest('.opt'); if (!el) return;
    if (el.classList.contains('closed')) {
      var nb = (dayBarbers || []).find(function (b) { return b.id === el.dataset.id; });
      showError((nb ? nb.name : 'Barber ini') + (nb && nb.status === 'off' ? ' libur' : ' belum membuka slot booking') + ' pada tanggal ini. Silakan pilih barber atau tanggal lain.');
      return;
    }
    state.barber = opts.barbers.find(function (b) { return b.id === el.dataset.id; });
    select(this, el); showError(''); loadSlots();
  });
  $('dates').addEventListener('click', function (e) {
    var el = e.target.closest('.opt'); if (!el) return;
    state.date = el.dataset.date;
    select(this, el); showError(''); loadBarbers();
  });
  $('slots').addEventListener('click', function (e) {
    var el = e.target.closest('.opt'); if (!el || el.disabled) return;
    state.time = el.dataset.time;
    select(this, el); showError(''); updateSummary();
  });

  $('form').addEventListener('submit', function (e) {
    e.preventDefault();
    showError('');
    var name = $('name').value.trim();
    var phone = normPhone($('phone').value);
    if (name.length < 2) { showError('Nama harus diisi (minimal 2 karakter).'); return; }
    if (phone.length < 9 || phone.length > 15) { showError('Nomor WhatsApp tidak valid.'); return; }
    var btn = $('submitBtn');
    btn.disabled = true; btn.textContent = 'Mengirim...';
    rpc('public_create_booking', { payload: {
      name: name, phone: phone, notes: $('notes').value.trim(),
      service_id: state.service.id, barber_id: state.barber.id, branch_id: state.branch ? state.branch.id : '',
      date: state.date, time: state.time, website: $('website').value
    } }).then(function (r) {
      showSuccess(r, name);
    }).catch(function (err) {
      showError(err.message);
      btn.textContent = 'Kirim Booking';
      loadSlots(); // jam mungkin baru saja diambil orang lain
    });
  });

  function showSuccess(r, name) {
    $('form').classList.add('hidden');
    // nomor WhatsApp: cabang yang dipilih, lalu nomor toko
    var shopPhone = normPhone((state.branch && state.branch.phone) || opts.shop_phone);
    var hasWa = shopPhone.length >= 9;
    var waText = 'Halo ' + (opts.shop_name || '') + ', saya ' + name + ' sudah booking online.\n' +
      'Kode: ' + r.code + '\nLayanan: ' + state.service.name + (state.branch ? '\nCabang: ' + state.branch.name : '') + '\nBarber: ' + state.barber.name +
      '\nJadwal: ' + fmtDate(state.date) + ' pukul ' + state.time;
    var dp = Number(r.dp_amount || 0), dpBox = '';
    if (dp > 0) {
      waText += '\n\nSaya sudah membayar DP ' + rupiah(dp) + '. Bukti pembayaran saya lampirkan.';
      dpBox = '<div class="dp-box">' +
        '<div class="dp-title">Bayar DP ' + rupiah(dp) + '</div>' +
        '<div>Jadwal Anda kami tahan sampai pukul <b>' + esc(r.dp_due || '') + ' WIB</b> (' + esc(r.dp_hold_minutes || 30) + ' menit). ' +
          'Jika DP belum dibayar sampai batas itu, booking batal otomatis.</div>' +
        (r.payment_info ? '<div class="dp-pay"><div class="muted">Cara pembayaran</div>' + esc(r.payment_info).replace(/\n/g, '<br>') + '</div>' : '') +
        '<div class="muted" style="margin-top:6px;">' + (hasWa
          ? 'Setelah membayar, kirim bukti lewat tombol WhatsApp di bawah.'
          : 'Setelah membayar, simpan bukti transfer dan tunjukkan ke barbershop, atau hubungi barbershop untuk konfirmasi.') +
          ' DP dipotong dari tagihan saat Anda datang.</div>' +
      '</div>';
    }
    $('success').innerHTML =
      '<div class="muted">Kode booking Anda</div>' +
      '<div class="code">' + esc(r.code) + '</div>' +
      '<p style="margin:0 0 12px;">' + esc(r.message || 'Booking berhasil dikirim.') + '</p>' +
      '<div class="summary" style="text-align:left;" >' +
        '<div><b>Layanan</b> ' + esc(state.service.name) + '</div>' +
        (state.branch ? '<div><b>Cabang</b> ' + esc(state.branch.name) + (state.branch.address ? '<br><span class="muted">' + esc(state.branch.address) + '</span>' : '') + '</div>' : '') +
        '<div><b>Barber</b> ' + esc(state.barber.name) + '</div>' +
        '<div><b>Jadwal</b> ' + esc(fmtDate(state.date)) + ', pukul ' + esc(state.time) + '</div>' +
      '</div>' +
      (dp > 0 ? dpBox : '<div class="msg info">Simpan kode ini dan tunjukkan saat datang. Status booking: menunggu konfirmasi.</div>') +
      (hasWa ? '<a class="btn wa" target="_blank" rel="noopener" href="https://wa.me/' + shopPhone + '?text=' + encodeURIComponent(waText) + '">' +
        (dp > 0 ? 'Kirim Bukti DP lewat WhatsApp' : 'Kirim ke WhatsApp Barbershop') + '</a>' : '') +
      '<button type="button" class="btn ghost" onclick="location.reload()">Booking Lagi</button>';
    $('success').classList.remove('hidden');
    window.scrollTo({ top: 0, behavior: 'smooth' });
  }

  if (!URL_BASE || !KEY) { fatal('Konfigurasi aplikasi belum lengkap. Hubungi barbershop.'); return; }
  if (TOKO === null) { fatal('Link booking tidak valid. Periksa kembali link dari barbershop.'); return; }

  var NOT_FOUND = {}, NO_BOOKING = {};
  (TOKO ? rpc('public_tenant_info').then(function (t) {
    if (!t || !t.found) throw NOT_FOUND;
  }) : Promise.resolve()).then(function () {
    return rpc('public_booking_options');
  }).then(function (o) {
    if (o && o.booking_enabled === false) throw NO_BOOKING;
    opts = o || {};
    opts.services = opts.services || [];
    opts.barbers = opts.barbers || [];
    opts.branches = opts.branches || [];
    if (opts.branches.length === 1) state.branch = opts.branches[0]; // satu cabang: langsung terpilih
    if (opts.branches.length > 1) {
      $('branchSec').classList.remove('hidden');
      $('heroSub').textContent = 'Pilih layanan, cabang, tanggal, barber, dan jam yang Anda inginkan.';
    }
    renumber();
    if (opts.shop_name) {
      $('shopName').textContent = 'Booking ' + opts.shop_name;
      document.title = 'Booking Online - ' + opts.shop_name;
    }
    renderServices(); renderBranches(); renderDates();
    // tanggal hari ini langsung terpilih agar barber yang bertugas langsung tampil
    state.date = opts.today;
    var first = $('dates').querySelector('.opt');
    if (first) first.classList.add('sel');
    loadBarbers();
    $('loading').classList.add('hidden');
    $('form').classList.remove('hidden');
  }).catch(function (e) {
    if (e === NOT_FOUND) {
      fatal('Toko "' + TOKO + '" tidak ditemukan atau sedang tidak aktif. Periksa kembali link booking dari barbershop.');
      return;
    }
    if (e === NO_BOOKING) {
      fatal('Booking online belum tersedia untuk toko ini. Silakan hubungi barbershop langsung.');
      return;
    }
    fatal('Gagal memuat data booking: ' + e.message);
  });
})();
