/* =========================================================================
   PENGATURAN APLIKASI BARBERSYNC PRO
   Isi dari Supabase Dashboard > Project Settings > API (atau Data API):
   - SUPABASE_URL      : Project URL, contoh https://abcdefghijkl.supabase.co
   - SUPABASE_ANON_KEY : kunci "anon" / "publishable" (AMAN untuk browser)
   JANGAN pernah mengisi kunci service_role / secret di sini.

   Lingkungan dipilih otomatis dari alamat yang dibuka:
   - Alamat di PRODUCTION_HOSTS  -> database PRODUKSI (data asli)
   - Alamat lain (preview branch Cloudflare, localhost, dll.) -> database STAGING
   Jika nanti memakai domain sendiri, tambahkan domain itu ke PRODUCTION_HOSTS.
   ========================================================================= */
(function () {
  var PRODUCTION_HOSTS = ['barbersync-pro.pages.dev'];

  var ENVIRONMENTS = {
    production: {
      SUPABASE_URL: 'https://zjbesgtwjxjsrpbhzhhz.supabase.co',
      SUPABASE_ANON_KEY: 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InpqYmVzZ3R3anhqc3JwYmh6aGh6Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTUwNjI3MjksImV4cCI6MjExMDYzODcyOX0._o87fnLG4Hpeyz8j1h5ozcy3z3gxPAF4ikxzjD_ic18'
    },
    staging: {
      SUPABASE_URL: 'https://cjmmvyirrwdstegtpjme.supabase.co',
      SUPABASE_ANON_KEY: 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImNqbW12eWlycndkc3RlZ3Rwam1lIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTYyNzk3NzUsImV4cCI6MjExMTg1NTc3NX0.vE6xn0MrTMirQPY4CZD6TS60Ha2Tn417Se7jyZSp5o0'
    }
  };

  var env = PRODUCTION_HOSTS.indexOf(location.hostname) !== -1 ? 'production' : 'staging';
  var cfg = ENVIRONMENTS[env];
  cfg.ENV = env;
  window.BARBERSYNC_CONFIG = cfg;

  // Penanda jelas agar tidak tertukar antara uji coba dan data asli.
  if (env === 'staging') {
    var showBadge = function () {
      if (!document.body || document.getElementById('bsEnvBadge')) return;
      var b = document.createElement('div');
      b.id = 'bsEnvBadge';
      b.textContent = 'STAGING - data uji coba';
      b.setAttribute('style', 'position:fixed;left:50%;bottom:10px;transform:translateX(-50%);z-index:2147483647;' +
        'background:#C98A1E;color:#fff;font:700 12px/1 system-ui,sans-serif;padding:7px 12px;border-radius:999px;' +
        'box-shadow:0 4px 14px rgba(0,0,0,.2);pointer-events:none;letter-spacing:.3px;');
      document.body.appendChild(b);
    };
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', showBadge);
    else showBadge();
  }
})();
