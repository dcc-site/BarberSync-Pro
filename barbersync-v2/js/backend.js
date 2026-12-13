/* =========================================================================
   ADAPTER BACKEND BARBERSYNC PRO
   Satu-satunya tempat aplikasi berbicara ke penyedia backend (saat ini Supabase):
   login/sesi, pemanggilan fungsi database (RPC), dan Edge Function.
   Bila suatu saat pindah ke backend lain, cukup file ini yang diganti; app.js,
   booking.js, dan landing.js hanya memakai window.BarberSyncBackend.

   Konfigurasi (alamat + kunci publik) dibaca dari config.js (window.BARBERSYNC_CONFIG).
   JANGAN pernah menaruh kunci service_role / secret di sisi browser.

   API:
     signIn(email, password)  -> { token, user: { id, email } }   (salah password: pesan Indonesia)
     signOut()                -> Promise
     requireSession()         -> Promise (gagal bila belum/tidak lagi login)
     onSignedOut(fn)          -> fn dipanggil bila sesi berakhir (token dicabut, logout di tab lain)
     call(fn, args)           -> hasil fungsi database, WAJIB sudah login
     callOptional(fn, args)   -> hasil fungsi database, boleh tanpa login (sesi dipakai bila ada)
     callPublic(fn, args, o)  -> fungsi database publik tanpa sesi & tanpa library
                                 (halaman booking / landing); o.toko = slug toko tujuan
     invoke(name, body)       -> hasil Edge Function, WAJIB sudah login
     isConfigured()           -> true bila alamat & kunci publik sudah diisi di config.js
   Semua kegagalan dilempar sebagai Error dengan pesan yang siap ditampilkan.
   ========================================================================= */
(function () {
  'use strict';
  var CFG = window.BARBERSYNC_CONFIG || {};
  var URL_BASE = String(CFG.SUPABASE_URL || '').trim().replace(/\/+$/, '');
  var KEY = String(CFG.SUPABASE_ANON_KEY || '').trim();

  var sb = null;
  var signedOutHandlers = [];

  function client() {
    if (sb) return sb;
    if (!window.supabase || !isConfigured()) {
      throw new Error('Konfigurasi Supabase belum diisi. Isi SUPABASE_URL dan SUPABASE_ANON_KEY di file config.js.');
    }
    sb = window.supabase.createClient(URL_BASE, KEY, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false }
    });
    sb.auth.onAuthStateChange(function (event) {
      // SIGNED_OUT = refresh token tidak valid/dicabut, atau logout dari tab lain
      if (event !== 'SIGNED_OUT') return;
      signedOutHandlers.forEach(function (fn) { try { fn(); } catch (e) {} });
    });
    return sb;
  }

  function toError(error) {
    var msg = (error && (error.message || error.error_description || error.msg)) || String(error);
    if (error && (error.code === 'PGRST301' || /jwt|not authenticated/i.test(msg))) {
      msg = 'Sesi berakhir, silakan masuk lagi';
    }
    return new Error(msg);
  }

  async function requireSession() {
    var r = await client().auth.getSession();
    if (r.error && !(r.data && r.data.session)) {
      // Gangguan koneksi saat memperbarui sesi: jangan dianggap logout
      throw new Error('Koneksi ke server bermasalah. Periksa internet Anda lalu coba lagi.');
    }
    if (!r.data || !r.data.session) throw new Error('Sesi berakhir, silakan masuk lagi');
  }

  async function callOptional(fn, args) {
    var res = await client().rpc(fn, args || {});
    if (res.error) throw toError(res.error);
    return res.data;
  }

  async function call(fn, args) {
    await requireSession();
    return callOptional(fn, args);
  }

  async function invoke(name, body) {
    await requireSession();
    var res = await client().functions.invoke(name, { body: body });
    if (res.error) {
      var m = res.error.message;
      try {
        if (res.error.context && typeof res.error.context.json === 'function') {
          var j = await res.error.context.json();
          if (j && j.error) m = j.error;
        }
      } catch (e) {}
      throw new Error(m);
    }
    if (res.data && res.data.error) throw new Error(res.data.error);
    return res.data;
  }

  async function signIn(email, password) {
    var r = await client().auth.signInWithPassword({
      email: String(email || '').trim().toLowerCase(),
      password: String(password || '')
    });
    if (r.error) {
      throw new Error(/invalid login/i.test(r.error.message) ? 'Email atau password tidak sesuai.' : r.error.message);
    }
    var u = r.data.user || {};
    return { token: r.data.session.access_token, user: { id: u.id, email: u.email } };
  }

  function signOut() {
    try { return client().auth.signOut(); } catch (e) { return Promise.resolve(); }
  }

  function onSignedOut(fn) {
    if (typeof fn === 'function') signedOutHandlers.push(fn);
  }

  // Tanpa library & tanpa sesi: dipakai halaman publik (booking, landing).
  function callPublic(fn, args, o) {
    var headers = { 'Content-Type': 'application/json', apikey: KEY, Authorization: 'Bearer ' + KEY };
    if (o && o.toko) headers['X-Barbersync-Toko'] = o.toko; // database memilih toko dari header ini
    return fetch(URL_BASE + '/rest/v1/rpc/' + fn, {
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

  function isConfigured() {
    return !!(URL_BASE && KEY && !/YOUR-PROJECT-REF|YOUR-ANON-PUBLIC-KEY/.test(URL_BASE + KEY));
  }

  window.BarberSyncBackend = {
    isConfigured: isConfigured,
    signIn: signIn,
    signOut: signOut,
    requireSession: requireSession,
    onSignedOut: onSignedOut,
    call: call,
    callOptional: callOptional,
    callPublic: callPublic,
    invoke: invoke
  };
})();
