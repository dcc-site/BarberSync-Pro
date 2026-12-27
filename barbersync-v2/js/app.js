    /* =========================================================================
       JEMBATAN SERVER — menggantikan google.script.run (Apps Script)
       Pemanggilan ke backend lewat js/backend.js (window.BarberSyncBackend);
       alamat & kunci publik ada di config.js.
       ========================================================================= */
    // Aturan password akun baru / password baru: minimal 8 karakter, berisi huruf dan angka.
    // Ditegakkan juga di edge function admin-users dan platform-tenants.
    var PASS_RULE_TEXT = 'Minimal 8 karakter, berisi huruf dan angka';
    function passwordProblem(pass, who) {
      pass = String(pass || '');
      who = who || 'Password';
      if (pass.length < 8) return who + ' minimal 8 karakter.';
      if (!/[A-Za-z]/.test(pass) || !/[0-9]/.test(pass)) return who + ' harus berisi huruf dan angka.';
      return '';
    }

    (function initBackendAdapter() {
      // Semua komunikasi ke backend (login, fungsi database, Edge Function) ada di js/backend.js.
      var BE = window.BarberSyncBackend;
      if (!BE) throw new Error('js/backend.js belum dimuat.');
      var rpc = BE.call;
      function adminUsers(body) { return BE.invoke('admin-users', body); }
      // Pengelola platform (bukan pengguna toko): fungsi platform-tenants menolak akun lain.
      function platformTenants(body) { return BE.invoke('platform-tenants', body); }

      BE.onSignedOut(function() {
        try {
          if (typeof APP_STATE !== 'undefined' && APP_STATE.currentUser) {
            handleLogout();
            if (typeof showToast === 'function') showToast('warning', 'Sesi berakhir, silakan masuk lagi.');
          }
        } catch (e) {}
      });

      var serverMethods = {
        loginUser: async function(email, password) {
          var r = await BE.signIn(email, password);
          var user;
          try {
            user = await rpc('get_my_profile');
          } catch (e) {
            // Akun khusus pengelola platform tidak terdaftar di toko mana pun.
            if (/Sesi tidak valid/i.test(String(e && e.message))) {
              var who = null;
              try { who = await platformTenants({ action: 'whoami' }); } catch (e2) {}
              if (who && who.platform_admin) {
                return {
                  token: r.token,
                  user: { id: r.user.id, name: 'Pengelola Platform', email: r.user.email, role: 'platform', status: 'active', barberProfile: null }
                };
              }
            }
            await BE.signOut();
            throw e;
          }
          return { token: r.token, user: user };
        },

        // Transaksi & booking hanya sejak awal bulan lalu, atau sejak `from` bila lebih lama (lihat RIWAYAT LAMA).
        getAllAppData: async function(t, from) {
          var load = rpc('get_recent_app_data', { p_from: from || null }).catch(function(e) {
            // database belum punya fungsi ini: muat semuanya seperti dulu
            if (/could not find the function/i.test(String(e && e.message))) return rpc('get_all_app_data');
            throw e;
          });
          // pengumuman platform ikut dimuat; bila gagal, data toko tetap tampil
          var r = await Promise.all([load, rpc('public_announcement').catch(function() { return null; })]);
          if (r[0] && typeof r[0] === 'object') r[0].announcement = r[1];
          return r[0];
        },
        getAppHistory: function(t, from, until) { return rpc('get_app_history', { p_from: from, p_until: until }); },
        // pengumuman platform: boleh tanpa login (halaman masuk)
        getAnnouncement: function() { return BE.callOptional('public_announcement'); },
        getLiveUpdates: function() { return rpc('get_live_updates'); },
        getMyTenantInfo: function() { return rpc('public_tenant_info'); },

        checkTransaction: function(t, payload) { return rpc('check_transaction', { payload: payload }); },
        createTransaction: function(t, payload) { return rpc('create_transaction', { payload: payload }); },
        voidTransaction: function(t, id, reason) { return rpc('void_transaction', { p_id: id, p_reason: reason || null }); },

        saveBarberSchedule: function(t, payload) { return rpc('save_barber_schedule', { payload: payload }); },
        saveUserPermissions: function(t, payload) { return rpc('save_user_permissions', { payload: payload }); },
        saveStaffBranchRoles: function(t, barberId, roles) { return rpc('save_staff_branch_roles', { p_barber: barberId, p_roles: roles }); },
        resetUserPermissions: function(t, userId) { return rpc('reset_user_permissions', { p_user_id: userId }); },
        saveBarberSlotDay: function(t, payload) { return rpc('save_barber_slot_day', { payload: payload }); },
        saveBarberBookingSchedule: function(t, payload) { return rpc('save_barber_booking_schedule', { payload: payload }); },
        deleteBarberSlotDay: function(t, barberId, date) { return rpc('delete_barber_slot_day', { p_barber_id: barberId, p_date: date }); },
        saveBarberTimeOff: function(t, payload) { return rpc('save_barber_time_off', { payload: payload }); },
        deleteBarberTimeOff: function(t, id) { return rpc('delete_barber_time_off', { p_id: id }); },

        saveAppointment: function(t, payload) { return rpc('save_appointment', { payload: payload }); },
        getBarberSlots: function(t, barberId, date, serviceId) { return rpc('staff_barber_slots', { p_barber_id: barberId, p_date: date, p_service_id: serviceId }); },
        updateAppointmentStatus: function(t, id, status) { return rpc('update_appointment_status', { p_id: id, p_status: status }); },
        updateBookingDp: function(t, id, action, method) { return rpc('update_booking_dp', { p_id: id, p_action: action, p_method: method || '' }); },
        deleteAppointment: function(t, id) { return rpc('delete_appointment', { p_id: id }); },

        saveCustomer: function(t, payload) { return rpc('save_customer', { payload: payload }); },
        deleteCustomer: function(t, id) { return rpc('delete_customer', { p_id: id }); },
        mergeCustomers: function(t, ids) { return rpc('merge_customers', { p_ids: ids }); },

        saveBarber: async function(t, p) {
          p = p || {};
          var name = String(p.name || '').trim();
          var email = String(p.email || '').trim().toLowerCase();
          var pass = String(p.password || '').trim();
          var staffRole = ['cashier', 'manager', 'barber'].indexOf(p.staff_role) === -1 ? 'barber' : p.staff_role;
          var sysRole = staffRole === 'cashier' ? 'admin' : staffRole; // cashier->admin, manager->manager, barber->barber
          if (!name) throw new Error('Nama Staff wajib diisi.');

          var uid = p.user_id || '';
          var linkedOwner = uid && typeof APP_STATE !== 'undefined' && (APP_STATE.data.users || []).some(function(u) { return u.id === uid && u.role === 'owner'; });
          if (linkedOwner) {
            // Owner yang ikut melayani: akun login & role Owner tidak diubah
            return rpc('save_barber', { payload: Object.assign({}, p, { user_id: uid, staff_role: 'barber', email: '', password: '' }) });
          }
          // Batas staf paket dicek di sini juga, sebelum akun login dibuat: bila hanya database yang
          // menolak, akun login staf baru sudah telanjur terbuat tanpa data staf.
          var plan = typeof APP_STATE !== 'undefined' && APP_STATE.data && APP_STATE.data.plan;
          if (!p.id && plan && plan.max_staff != null &&
              (APP_STATE.data.barbers || []).filter(function(b) { return !b.archived_at; }).length >= Number(plan.max_staff)) {
            throw new Error('Paket toko Anda hanya mencakup ' + plan.max_staff + ' staf. Arsipkan staf yang sudah tidak bekerja, atau upgrade paket / tambah staf.');
          }
          if (!p.id && !email) throw new Error('Email Staff wajib diisi untuk login aplikasi.');
          if (!p.id && !pass) throw new Error('Password login wajib diisi.');
          if (pass && passwordProblem(pass, 'Password login')) throw new Error(passwordProblem(pass, 'Password login'));
          if (uid || email) {
            if (!uid && !pass) throw new Error('Password login wajib diisi.');
            var res = await adminUsers({
              action: 'upsert_user',
              id: uid || undefined,
              name: name,
              email: email || undefined,
              password: pass || undefined,
              role: sysRole
            });
            uid = res.id;
          }
          return rpc('save_barber', { payload: Object.assign({}, p, { user_id: uid || null, staff_role: staffRole }) });
        },
        updateBarberStatus: function(t, id, status) { return rpc('update_barber_status', { p_id: id, p_status: status }); },
        deleteBarber: function(t, id) { return rpc('delete_barber', { p_id: id }); },

        saveService: function(t, payload) { return rpc('save_service', { payload: payload }); },
        deleteService: function(t, id) { return rpc('delete_service', { p_id: id }); },

        saveProduct: function(t, payload) { return rpc('save_product', { payload: payload }); },
        adjustProductStock: function(t, id, qty, notes, branchId) { return rpc('adjust_product_stock', Object.assign({ p_id: id, p_qty: Number(qty), p_notes: notes || null }, branchId ? { p_branch_id: branchId } : {})); },
        transferProductStock: function(t, id, from, to, qty) { return rpc('transfer_product_stock', { p_id: id, p_from: from, p_to: to, p_qty: Number(qty) }); },
        deleteProduct: function(t, id) { return rpc('delete_product', { p_id: id }); },

        createCommissionPayout: function(t, payload) { return rpc('create_commission_payout', { payload: payload }); },
        markPayoutPaid: function(t, id) { return rpc('mark_payout_paid', { p_id: id }); },
        deleteCommissionPayout: function(t, id) { return rpc('delete_commission_payout', { p_id: id }); },
        listEmployeeAdvances: function(t) { return rpc('list_employee_advances', {}); },
        saveEmployeeAdvance: function(t, payload) { return rpc('save_employee_advance', { payload: payload }); },
        setEmployeeAdvanceRepaid: function(t, id, repaid) { return rpc('set_employee_advance_repaid', { p_id: id, p_repaid: !!repaid }); },
        deleteEmployeeAdvance: function(t, id) { return rpc('delete_employee_advance', { p_id: id }); },
        requestEmployeeAdvance: function(t, payload) { return rpc('request_employee_advance', { payload: payload }); },
        cancelEmployeeAdvanceRequest: function(t, id) { return rpc('cancel_employee_advance_request', { p_id: id }); },
        reviewEmployeeAdvance: function(t, payload) { return rpc('review_employee_advance', { payload: payload }); },
        getPayroll: function(t, month) { return rpc('payroll_rows', { p_month: month }); },
        attendanceMonth: function(t, month, barber) { return rpc('attendance_month', { p_month: month, p_barber: barber || null }); },
        rosterMonth: function(t, month) { return rpc('roster_month', { p_month: month }); },
        saveBarberRoster: function(t, payload) { return rpc('save_barber_roster', { payload: payload }); },
        saveAttendanceSettings: function(t, payload) { return rpc('save_attendance_settings', { payload: payload }); },
        shiftEditHistory: function(t, month, barber) { return rpc('shift_edit_history', { p_month: month, p_barber: barber }); },
        setPayrollProtection: function(t, payload) { return rpc('set_payroll_protection', { payload: payload }); },
        shiftOpen: function(t, payload) { return rpc('shift_open', { payload: payload }); },
        shiftClose: function(t, payload) { return rpc('shift_close', { payload: payload }); },
        shiftUpdate: function(t, payload) { return rpc('shift_update', { payload: payload }); },
        shiftDelete: function(t, id) { return rpc('shift_delete', { p_id: id }); },
        shiftReport: function(t, id) { return rpc('shift_report', { p_id: id }); },
        shiftPendingTips: function(t, barberId) { return rpc('shift_pending_tips', { p_barber: barberId || null }); },

        saveExpense: function(t, payload) { return rpc('save_expense', { payload: payload }); },
        deleteExpense: function(t, id) { return rpc('delete_expense', { p_id: id }); },

        saveShopSettings: function(t, payload) { return rpc('save_shop_settings', { payload: payload }); },
        saveMemberCard: function(t, config, bg) { return rpc('save_member_card', { p_config: config, p_bg: bg }); },
        getMemberCardBg: function() { return rpc('member_card_bg', {}); },
        savePermissions: function(t, payload) { return rpc('save_permissions', { payload: payload }); },

        saveBranch: function(t, payload) { return rpc('save_branch', { payload: payload }); },
        saveBranchQris: function(t, branchId, payload, dynamic) { return rpc('save_branch_qris', { p_branch_id: branchId, p_payload: payload, p_dynamic: dynamic }); },
        deleteBranch: function(t, id) { return rpc('delete_branch', { p_id: id }); },

        saveUserAccount: async function(t, p) {
          p = p || {};
          var pass = String(p.password || '').trim();
          if (!p.name || !p.email || !p.role) throw new Error('Nama, email, dan jabatan pengguna wajib diisi.');
          if (!p.id && !pass) throw new Error('Password untuk akun baru wajib diisi.');
          if (pass && passwordProblem(pass)) throw new Error(passwordProblem(pass));
          return adminUsers({
            action: 'upsert_user',
            id: p.id || undefined,
            name: p.name,
            email: p.email,
            password: pass || undefined,
            role: p.role,
            status: p.status || 'active'
          });
        },
        deleteUserAccount: function(t, id) { return adminUsers({ action: 'delete_user', id: id }); },


        platformWhoami: function() { return platformTenants({ action: 'whoami' }); },
        platformListTenants: function() { return platformTenants({ action: 'list' }); },
        platformCreateTenant: function(p) { return platformTenants(Object.assign({ action: 'create' }, p || {})); },
        platformSetTenantStatus: function(id, status) { return platformTenants({ action: 'set_status', tenant_id: id, status: status }); },
        platformSetTenantPlan: function(payload) { return platformTenants(Object.assign({ action: 'set_plan' }, payload)); },
        platformSetAnnouncement: function(p) { return platformTenants(Object.assign({ action: 'set_announcement' }, p || {})); }
      };

      function createRunner(successCb, failureCb) {
        var proxy = {
          withSuccessHandler: function(fn) { return createRunner(fn, failureCb); },
          withFailureHandler: function(fn) { return createRunner(successCb, fn); }
        };
        Object.keys(serverMethods).forEach(function(name) {
          proxy[name] = function() {
            var args = Array.prototype.slice.call(arguments);
            var p;
            try { p = Promise.resolve(serverMethods[name].apply(null, args)); }
            catch (e) { p = Promise.reject(e); }
            p.then(
              function(res) { if (typeof successCb === 'function') successCb(res); },
              function(err) {
                if (typeof failureCb === 'function') failureCb(err instanceof Error ? err : new Error(String(err)));
                else console.error(err);
              }
            );
          };
        });
        return proxy;
      }

      window.google = window.google || {};
      window.google.script = window.google.script || {};
      window.google.script.run = createRunner(null, null);
    })();

    /* =========================================================================
       STATE APLIKASI GLOBAL & KONFIGURASI 12 MODUL
       ========================================================================= */
    var APP_STATE = {
      currentUser: null,
      activePage: 'dashboard',
      data: {
        serverDate: '',
        users: [],
        barbers: [],
        customers: [],
        services: [],
        products: [],
        appointments: [],
        transactions: [],
        transactionItems: [],
        stockLogs: [],
        commissionPayouts: [],
        expenses: [],
        settings: {}
      },
      pos: {
        cart: [],
        selectedCustomerId: '',
        defaultShiftBarberId: '',
        linkedAppointmentId: '',
        paymentMethod: 'Tunai',
        cashReceived: 0,
        tips: {},
        tipOpen: false,
        discountType: 'fixed',
        discountValue: 0,
        searchQuery: '',
        categoryFilter: 'ALL',
        tabFilter: 'ALL'
      },
      customerSearch: '',
      branchFilter: '',
      reportFilter: {
        period: 'today',
        startDate: '',
        endDate: ''
      },
      charts: {}
    };

    var MENU_CONFIG = [
      { id: 'dashboard', section: 'Utama', label: 'Dashboard', icon: 'layout-dashboard', roles: ['owner', 'manager', 'admin', 'barber'], subtitle: 'Ringkasan performa dan antrean aktif hari ini' },
      { id: 'pos', section: 'Operasional', label: 'Kasir (POS)', icon: 'shopping-bag', roles: ['owner', 'manager', 'admin', 'barber'], subtitle: 'Transaksi layanan, produk ritel, & cetak struk' },
      { id: 'transactions', section: 'Operasional', label: 'Riwayat Transaksi', icon: 'receipt-text', roles: ['owner', 'manager', 'admin', 'barber'], subtitle: 'Daftar transaksi kasir, cetak ulang struk, dan void transaksi' },
      { id: 'shifts', section: 'Operasional', label: 'Shift Kerja', icon: 'clock', roles: ['owner', 'manager', 'admin', 'barber'], subtitle: 'Buka & tutup shift barber, kehadiran, dan jam kerja' },
      { id: 'attendance', section: 'Operasional', label: 'Absensi', icon: 'clipboard-check', roles: ['owner', 'manager', 'admin', 'barber'], subtitle: 'Jadwal bulanan, status kehadiran, dan uang harian barber' },
      { id: 'booking', section: 'Operasional', label: 'Booking', icon: 'calendar-check', roles: ['owner', 'manager', 'admin', 'barber'], subtitle: 'Data reservasi pelanggan dari website yang tersinkron ke aplikasi' },
      { id: 'queue', section: 'Operasional', label: 'Antrean', icon: 'users', roles: ['owner', 'manager', 'admin', 'barber'], subtitle: 'Kelola alur antrean kursi barbershop secara real-time' },
      { id: 'schedule', section: 'Operasional', label: 'Jadwal', icon: 'calendar-clock', roles: ['owner', 'manager', 'barber'], subtitle: 'Jam kerja, jadwal booking, cabang, dan hari libur barber' },
      { id: 'branches', section: 'Master Data', label: 'Multi Cabang', icon: 'git-branch', roles: ['owner'], subtitle: 'Kelola daftar cabang barbershop dan lokasi operasional' },
      { id: 'customers', section: 'Master Data', label: 'Pelanggan', icon: 'contact', roles: ['owner', 'manager', 'admin'], subtitle: 'Database pelanggan, barber favorit, & catatan potongan' },
      { id: 'barbers', section: 'Master Data', label: 'Data Barber', icon: 'scissors', roles: ['owner', 'manager'], subtitle: 'Profil staff, gaji pokok, proteksi gaji, komisi, dan target bonus' },
      { id: 'services', section: 'Master Data', label: 'Layanan', icon: 'sparkles', roles: ['owner', 'manager'], subtitle: 'Katalog jasa potong rambut, grooming, & perawatan' },
      { id: 'products', section: 'Master Data', label: 'Produk', icon: 'package', roles: ['owner', 'manager', 'admin'], subtitle: 'Inventaris produk ritel & pemantauan stok minimum' },
      { id: 'commissions', section: 'Keuangan', label: 'Gaji & Komisi', icon: 'award', roles: ['owner', 'manager', 'barber'], subtitle: 'Gaji bulanan staf: gaji pokok, komisi, proteksi gaji, bonus, dan pembayaran' },
      { id: 'advances', section: 'Keuangan', label: 'Bon Karyawan', icon: 'hand-coins', roles: ['owner', 'manager', 'barber'], subtitle: 'Kasbon karyawan yang otomatis memotong gaji bulanan' },
      { id: 'expenses', section: 'Keuangan', label: 'Pengeluaran', icon: 'receipt', roles: ['owner', 'manager'], subtitle: 'Pencatatan biaya operasional harian dan bulanan' },
      { id: 'reports', section: 'Keuangan', label: 'Laporan', icon: 'bar-chart-3', roles: ['owner', 'manager'], subtitle: 'Laporan omzet, laba bersih, & export data keuangan' },
      { id: 'permissions', section: 'Pengaturan', label: 'Hak Akses', icon: 'shield-check', roles: ['owner'], subtitle: 'Atur menu yang bisa dibuka setiap jabatan atau orang tertentu' },
      { id: 'settings', section: 'Pengaturan', label: 'Pengaturan Toko', icon: 'settings', roles: ['owner'], subtitle: 'Identitas, struk, kartu member, & akun' },
      { id: 'platform', section: 'Platform', label: 'Kelola Toko', icon: 'store', roles: ['owner'], subtitle: 'Daftarkan toko baru & atur status toko pelanggan BarberSync' }
    ];

    /* =========================================================================
       HELPER UTILITAS UMUM
       ========================================================================= */
    function formatRupiah(num) {
      var val = Number(num || 0);
      if (isNaN(val)) val = 0;
      return 'Rp ' + Math.round(val).toLocaleString('id-ID');
    }

    /* Nomor untuk link wa.me: hanya angka & awalan 0 diganti 62 (08xx -> 628xx) */
    function waPhone(p) {
      var v = String(p || '').replace(/[^0-9]/g, '');
      if (v.charAt(0) === '0') v = '62' + v.slice(1);
      return v;
    }

    function escapeHtml(str) {
      if (str === null || str === undefined) return '';
      return String(str)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
    }

    function showLoading(msg) {
      document.getElementById('loadingText').textContent = msg || 'Memproses...';
      document.getElementById('loadingMask').classList.remove('hidden');
    }

    function hideLoading() {
      document.getElementById('loadingMask').classList.add('hidden');
    }

    function showToast(icon, title) {
      Swal.fire({
        toast: true,
        position: 'top-end',
        icon: icon,
        title: title,
        showConfirmButton: false,
        timer: 2600,
        timerProgressBar: true
      });
    }

    function handleServerError(err) {
      hideLoading();
      var msg = '';
      if (!err) {
        msg = 'Terjadi kesalahan sistem. Silakan coba lagi.';
      } else if (typeof err === 'string') {
        msg = err;
      } else if (typeof err === 'object') {
        if (typeof err.message === 'string' && err.message && err.message !== '[object Object]') {
          msg = err.message;
        } else if (typeof err.error === 'string' && err.error && err.error !== '[object Object]') {
          msg = err.error;
        } else if (err.message && typeof err.message === 'object') {
          msg = err.message.message || err.message.error || JSON.stringify(err.message);
        } else if (err.error && typeof err.error === 'object') {
          msg = err.error.message || err.error.error || JSON.stringify(err.error);
        } else if (err.statusText && typeof err.statusText === 'string') {
          msg = err.statusText;
        } else {
          try {
            var json = JSON.stringify(err);
            msg = (json && json !== '{}') ? json : '';
          } catch (e) {
            msg = '';
          }
        }
      }
      if (!msg || msg === '[object Object]') {
        msg = 'Terjadi kesalahan pada sistem. Silakan coba beberapa saat lagi.';
      }
      Swal.fire({
        icon: 'error',
        title: 'Terjadi Kesalahan',
        text: msg,
        confirmButtonColor: '#1D4FCB'
      });
    }

    function openModal(htmlContent) {
      var modal = document.getElementById('dynamicModal');
      document.getElementById('dynamicModalContent').innerHTML = htmlContent;
      modal.classList.remove('hidden');
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    function closeModal() {
      document.getElementById('dynamicModal').classList.add('hidden');
      document.getElementById('dynamicModalContent').innerHTML = '';
    }

    function toggleMobileSidebar() {
      document.getElementById('appSidebar').classList.toggle('open');
      document.getElementById('sidebarBackdrop').classList.toggle('active');
    }

    function closeMobileSidebar() {
      document.getElementById('appSidebar').classList.remove('open');
      document.getElementById('sidebarBackdrop').classList.remove('active');
    }

    function toggleTabletSidebar() {
      document.getElementById('appSidebar').classList.toggle('expanded-tablet');
    }

    // Staf/pelanggan yang diarsipkan tidak ada di daftar aktif (APP_STATE.data.barbers/customers),
    // tetapi namanya tetap perlu tampil di riwayat, struk, dan laporan.
    function findBarberAny(id) {
      if (!id) return null;
      var d = APP_STATE.data || {};
      var match = function(x) { return x.id === id; };
      return (d.barbers || []).find(match) || (d.archivedBarbers || []).find(match) || null;
    }
    function findCustomerAny(id) {
      if (!id) return null;
      var d = APP_STATE.data || {};
      var match = function(x) { return x.id === id; };
      return (d.customers || []).find(match) || (d.archivedCustomers || []).find(match) || null;
    }

    function getCustomerName(id) {
      if (!id) return 'Pelanggan Umum (Walk-in)';
      var c = findCustomerAny(id);
      return c ? c.name : 'Pelanggan Umum';
    }

    function getBarberName(id) {
      if (!id) return '-';
      var b = findBarberAny(id);
      return b ? b.name : '-';
    }

    function getServiceName(id) {
      if (!id) return '-';
      var s = APP_STATE.data.services.find(function(x) { return x.id === id; });
      return s ? s.name : '-';
    }

    function getUserName(id) {
      if (!id) return 'Sistem';
      var u = APP_STATE.data.users.find(function(x) { return x.id === id; });
      return u ? u.name : id;
    }

    function getUserLinkedBarber() {
      var user = APP_STATE.currentUser;
      if (!user || user.role !== 'barber') return null;
      var barbers = APP_STATE.data.barbers || [];
      if (user.barberProfile && user.barberProfile.id) {
        var byProfile = barbers.find(function(b) { return String(b.id) === String(user.barberProfile.id); });
        if (byProfile) return byProfile;
      }
      var byUserId = barbers.find(function(b) { return String(b.user_id) === String(user.id); });
      if (byUserId) return byUserId;
      var cleanUserName = String(user.name || '').trim().toLowerCase();
      return barbers.find(function(b) { return String(b.name || '').trim().toLowerCase() === cleanUserName; }) || null;
    }

    /* =========================================================================
       AUTENTIKASI & NAVIGASI SPA
       ========================================================================= */
    function handleLoginSubmit(event) {
      event.preventDefault();
      var email = document.getElementById('loginEmail').value.trim();
      var pass = document.getElementById('loginPassword').value.trim();
      var remember = document.getElementById('rememberMeCheck').checked;
      showLoading('Memverifikasi akun...');

      google.script.run
        .withSuccessHandler(function(res) {
          try {
            if (remember) {
              window.localStorage.setItem('barbersync_token', res.token);
              window.localStorage.setItem('barbersync_email', email);
            } else {
              window.localStorage.removeItem('barbersync_token');
            }
          } catch (e) {}
          onLoginSuccess(res.user, res.token);
        })
        .withFailureHandler(handleServerError)
        .loginUser(email, pass);
    }

    function onLoginSuccess(user, token) {
      APP_STATE.currentUser = user;
      APP_STATE.authToken = token;
      try {
        if (token) {
          window.localStorage.setItem('barbersync_token', token);
        }
        window.localStorage.setItem('barbersync_user', JSON.stringify(user));
      } catch (e) {}
      document.getElementById('loginPage').classList.add('hidden');
      document.getElementById('appShell').classList.remove('hidden');

      document.body.classList.toggle('platform-mode', user.role === 'platform');
      document.getElementById('sidebarUserName').textContent = user.name;
      paintRoleLabel();
      document.getElementById('userAvatarInitial').textContent = user.name.charAt(0).toUpperCase();
      var tav = document.getElementById('topbarAvatar'); if (tav) tav.textContent = user.name.charAt(0).toUpperCase();
      var hav = document.getElementById('headerAvatar'); if (hav) hav.textContent = user.name.charAt(0).toUpperCase();

      if (user.role === 'platform') {
        // Akun khusus pengelola: tidak memuat data toko apa pun, langsung ke Kelola Toko.
        APP_STATE.isPlatformAdmin = true;
        APP_STATE.platformTenants = null;
        hideLoading();
        navigateTo('platform');
        return;
      }
      APP_STATE.isPlatformAdmin = false;
      renderSidebarMenu();
        refreshAllData(true);
      checkPlatformAdmin();
    }

    function staffRoleLabel(role) {
      return { platform: 'Pengelola Platform', owner: 'Owner', manager: 'Manager', admin: 'Kasir' }[role] || 'Barber';
    }
    function paintRoleLabel() {
      var label = staffRoleLabel((APP_STATE.currentUser || {}).role);
      document.getElementById('sidebarUserRole').textContent = label;
      document.getElementById('mobileRoleBadge').textContent = label;
    }

    // Menu "Kelola Toko" hanya muncul untuk pengelola platform (tabel platform_admins).
    function checkPlatformAdmin() {
      var u = APP_STATE.currentUser;
      if (!u || u.role !== 'owner') return;
      google.script.run
        .withSuccessHandler(function(res) {
          if (APP_STATE.currentUser !== u) return;
          APP_STATE.isPlatformAdmin = !!(res && res.platform_admin);
          if (APP_STATE.isPlatformAdmin) renderSidebarMenu();
        })
        .withFailureHandler(function() { APP_STATE.isPlatformAdmin = false; })
        .platformWhoami();
    }

    function handleLogout() {
      stopLiveUpdates();
      APP_STATE.setDirty = {}; APP_STATE.permDraft = null; APP_STATE.permTab = ''; APP_STATE.permUserId = '';
      try { if (window.BarberSyncBackend) window.BarberSyncBackend.signOut(); } catch (e) {}
      APP_STATE.currentUser = null;
      APP_STATE.authToken = null;
      APP_STATE.isPlatformAdmin = false;
      APP_STATE.platformTenants = null;
      APP_STATE.tenantSlug = null;
      document.body.classList.remove('platform-mode');
      try {
        window.localStorage.removeItem('barbersync_token');
        window.localStorage.removeItem('barbersync_user');
      } catch (e) {}
      document.getElementById('appShell').classList.add('hidden');
      document.getElementById('loginPage').classList.remove('hidden');
      document.getElementById('loginPassword').value = '';
    }

    function refreshAllData(isInitial) {
      if ((APP_STATE.currentUser || {}).role === 'platform') { APP_STATE.platformTenants = null; renderPlatformPage(); return; }
      showLoading('Menyinkronkan data BarberSync Pro...');
      google.script.run
        .withSuccessHandler(function(data) {
          hideLoading();
          APP_STATE.data = data;
          HISTORY.failed = false;
          renderAnnouncement(data.announcement);
          syncMyBranch(data);
          if (syncMyRole(data)) renderSidebarMenu();
          if (typeof applyBrandLogos === 'function') applyBrandLogos();
          if (!APP_STATE.reportFilter.startDate) {
            APP_STATE.reportFilter.startDate = data.serverDate;
            APP_STATE.reportFilter.endDate = data.serverDate;
          }
          document.getElementById('headerDateBadge').textContent = data.serverDate;
          liveMarkSeen(data.appointments);
          if (isInitial) {
            loadMyTenantSlug();
            startLiveUpdates();
            openFirstPage();
          } else {
            // izin akun ini bisa baru dicabut Owner
            if (APP_STATE.activePage && !hasModule(APP_STATE.activePage)) openFirstPage(); else renderActivePage();
            showToast('success', APP_STATE.syncToast || 'Data berhasil disinkronkan.');
            APP_STATE.syncToast = '';
          }
        })
        .withFailureHandler(function(err) {
          hideLoading();
          if (err && (err.expired || /Sesi (berakhir|tidak valid)/i.test(String(err.message || err)))) {
            handleLogout();
            showToast('warning', 'Sesi berakhir, silakan masuk lagi.');
          } else {
            if (isInitial) document.getElementById('mainContent').innerHTML = '<div class="card" style="text-align:center;padding:32px 20px;"><h3 style="font-weight:800;margin-bottom:6px;">Data belum bisa dimuat</h3>' +
              '<p style="color:var(--text-muted);margin-bottom:16px;">Periksa internet Anda, lalu coba lagi.</p><button type="button" class="btn btn-primary" onclick="refreshAllData(true)">Coba Lagi</button></div>';
            handleServerError(err);
          }
        })
        .getAllAppData(APP_STATE.authToken, isInitial ? '' : historyNeeded());
    }

    /* =========================================================================
       RIWAYAT LAMA: saat dibuka, aplikasi hanya memuat transaksi & booking sejak data.historyFrom
       (awal bulan lalu). Halaman yang menghitung rentang lebih lama memanggil historyReady(from) dulu,
       supaya tidak pernah menampilkan total dari data yang belum lengkap. Setelah data disinkronkan
       ulang, hanya rentang yang sedang dipakai halaman aktif yang ikut dimuat.
       Angka sepanjang waktu (layanan populer, kunjungan terakhir, jumlah booking) datang dari server.
       ========================================================================= */
    var HISTORY_ALL = '0001-01-01';
    var HISTORY = { loading: false, failed: false };

    // tanggal terlama yang dibutuhkan tampilan sekarang; '' = cukup data terbaru
    function historyNeeded() {
      var d = APP_STATE.data || {}, page = APP_STATE.activePage, from = '';
      if (page === 'transactions') from = trxHistoryFrom();
      else if (page === 'reports') from = reportRange()[0];
      else if (page === 'commissions' && APP_STATE.payrollView === 'range') from = (APP_STATE.payrollRange || {}).from || '';
      else if (page === 'booking' && bookingNeedsHistory()) from = HISTORY_ALL;
      // booking lama yang sedang dibayar di Kasir (DP-nya dibaca dari data booking)
      var id = APP_STATE.pos.linkedAppointmentId;
      var apt = id ? (d.appointments || []).find(function(a) { return a.id === id; }) : null;
      var day = apt ? String(apt.appointment_date).slice(0, 10) : '';
      if (day && (!from || day < from)) from = day;
      return from;
    }

    function trxHistoryFrom() { return APP_STATE.trxFilter.period === 'all' ? HISTORY_ALL : trxRange()[0]; }
    function bookingNeedsHistory() { return bookingFilter === 'history' || bookingFilter === 'all'; }

    // true bila data sejak `from` sudah lengkap. Bila belum, riwayatnya diambil lalu `done` (bawaan: halaman aktif) dijalankan.
    function historyReady(from, done) {
      var d = APP_STATE.data;
      if (!d.historyFrom || !from || from >= d.historyFrom) return true;
      if (HISTORY.loading) return false;
      if (HISTORY.failed && !done) { historyFailedHtml(); return false; }
      HISTORY.loading = true;
      showLoading('Memuat riwayat lama...');
      google.script.run
        .withSuccessHandler(function(h) {
          HISTORY.loading = false;
          hideLoading();
          if (!APP_STATE.currentUser) return;
          // data disinkronkan ulang selagi menunggu: potongan ini tidak lagi menyambung, halaman akan memintanya lagi
          if (APP_STATE.data === d) {
            ['transactions', 'transactionItems', 'appointments', 'stockLogs'].forEach(function(k) { d[k] = (h[k] || []).concat(d[k] || []); });
            d.bookingsBefore = h.bookingsBefore;
            d.historyFrom = h.historyFrom;
          }
          HISTORY.failed = false;
          (done || renderActivePage)();
        })
        .withFailureHandler(function(err) {
          HISTORY.loading = false;
          if (!done) HISTORY.failed = true;
          handleServerError(err);
          if (!done && APP_STATE.currentUser) renderActivePage();
        })
        .getAppHistory(APP_STATE.authToken, from, d.historyFrom);
      return false;
    }
    function historyFailedHtml() {
      document.getElementById('mainContent').innerHTML = '<div class="card" style="text-align:center;padding:32px 20px;"><h3 style="font-weight:800;margin-bottom:6px;">Riwayat lama belum bisa dimuat</h3>' +
        '<p style="color:var(--text-muted);margin-bottom:16px;">Periksa internet Anda, lalu coba lagi.</p>' +
        '<div style="display:flex;gap:8px;justify-content:center;flex-wrap:wrap;"><button type="button" class="btn btn-primary" onclick="historyRetry()">Coba Lagi</button>' +
        '<button type="button" class="btn btn-secondary" onclick="historyCancel()">Tampilkan Data Terbaru</button></div></div>';
    }
    function historyRetry() { HISTORY.failed = false; renderActivePage(); }
    function historyCancel() {
      HISTORY.failed = false;
      APP_STATE.trxFilter.period = 'today';
      APP_STATE.reportFilter.period = 'today';
      APP_STATE.payrollRange = null;
      bookingFilter = 'upcoming';
      renderActivePage();
    }

    /* Hak akses efektif: pengaturan khusus per pengguna > pengaturan per role > bawaan role */
    function getEffectiveModules() {
      var u = APP_STATE.currentUser;
      var d = APP_STATE.data || {};
      if (!u) return null;
      // hak khusus dibuat untuk jabatan utama, tidak dipakai saat peran per cabang berbeda (sama dengan has_module di database)
      var own = (!u.baseRole || u.baseRole === u.role) && (d.userPermissions || []).find(function(x) { return x.user_id === u.id; });
      var row = own || (d.permissions || []).find(function(p) { return p.role === u.role; });
      return row ? String(row.allowed_modules || '').split(',') : defaultModules(u.role);
    }
    /* Modul yang berlaku untuk tiap jabatan; harus sama dengan role_modules() di database */
    var ROLE_MODULES = {
      manager: ['dashboard', 'pos', 'booking', 'queue', 'schedule', 'booking_slots', 'customers', 'barbers', 'services', 'products', 'commissions', 'advances', 'expenses', 'reports'],
      admin: ['dashboard', 'pos', 'booking', 'queue', 'customers', 'products', 'commissions'],
      barber: ['dashboard', 'pos', 'booking', 'queue', 'schedule', 'booking_slots', 'customers', 'commissions']
    };
    function defaultModules(role) {
      if (role === 'admin') return ['dashboard', 'pos', 'booking', 'queue'];
      return (ROLE_MODULES[role] || []).filter(function(m) { return role === 'manager' || m !== 'customers'; });
    }
    // halaman pertama yang boleh dibuka akun ini
    function firstPage() {
      var m = hasModule('dashboard') ? { id: 'dashboard' } : MENU_CONFIG.find(function(x) { return hasModule(x.id); });
      return m ? m.id : '';
    }
    function openFirstPage() {
      var id = firstPage();
      if (id) { navigateTo(id); return; }
      renderSidebarMenu();
      document.getElementById('mainContent').innerHTML = '<div class="card" style="text-align:center;padding:32px 20px;"><h3 style="font-weight:800;margin-bottom:6px;">Belum ada menu untuk akun ini</h3>' +
        '<p style="color:var(--text-muted);">Minta Owner mengatur menu Anda di halaman Hak Akses, lalu masuk lagi.</p></div>';
    }

    function hasModule(id, ignorePlan) {
      var u = APP_STATE.currentUser;
      if (!u) return false;
      if (u.role === 'platform') return id === 'platform';
      if (id === 'platform') return !!APP_STATE.isPlatformAdmin;
      if (!ignorePlan && !planAllows(id)) return false;
      if (u.role === 'owner') return true;
      if (id === 'transactions') return hasModule('pos');
      if (id === 'shifts') return u.role === 'manager' || !!getMyStaffRow();
      if (id === 'attendance') return ((APP_STATE.data || {}).settings || {}).att_enabled === 'true' && (u.role === 'manager' || !!getMyStaffRow());
      if (id === 'advances') { if (getMyStaffRow()) return true; if (u.role !== 'manager') return false; }
      var target = MENU_CONFIG.find(function(m) { return m.id === id; });
      if ((ROLE_MODULES[u.role] || []).indexOf(id) === -1) return false;
      var mods = getEffectiveModules() || [];
      if (mods[0] === 'all') return target ? target.roles.indexOf(u.role) !== -1 : true;
      return mods.indexOf(id) !== -1;
    }

    /* =========================================================================
       PAKET LANGGANAN TOKO (data dari get_all_app_data().plan; dikunci juga di database)
       ========================================================================= */
    function planInfo() { return (APP_STATE.data && APP_STATE.data.plan) || null; }
    function planAllows(id) {
      var p = planInfo();
      return !p || (p.locked || []).indexOf(id) === -1;
    }
    function planDate(d) {
      if (!d) return '';
      var x = String(d).split('-');
      return new Date(Number(x[0]), Number(x[1]) - 1, Number(x[2])).toLocaleDateString('id-ID', { day: 'numeric', month: 'long', year: 'numeric' });
    }
    function planWaLink(msg) {
      var p = planInfo();
      if (!p || !p.contact_wa) return '';
      var shop = (APP_STATE.data.settings || {}).shop_name || 'toko saya';
      return 'https://wa.me/' + encodeURIComponent(p.contact_wa) + '?text=' + encodeURIComponent('Halo, saya dari ' + shop + '. ' + msg);
    }
    function showPlanUpgrade(id) {
      var p = planInfo() || {};
      var m = MENU_CONFIG.find(function(x) { return x.id === id; });
      var label = m ? m.label : id;
      var up = (p.upgrade || {})[id] || 'yang lebih tinggi';
      var wa = planWaLink('Saya ingin upgrade ke paket ' + up + ' untuk memakai fitur ' + label + '.');
      Swal.fire({
        icon: 'info',
        title: 'Fitur paket ' + up,
        html: '<b>' + escapeHtml(label) + '</b> tersedia mulai paket <b>' + escapeHtml(up) + '</b>. Paket toko Anda saat ini: <b>' + escapeHtml(p.plan_name || '-') + '</b>.' +
          (wa ? '' : '<br><br>Hubungi pengelola BarberSync untuk upgrade paket.'),
        showCancelButton: !!wa, confirmButtonText: wa ? 'Hubungi lewat WhatsApp' : 'Mengerti', cancelButtonText: 'Nanti saja'
      }).then(function(res) { if (res.isConfirmed && wa) window.open(wa, '_blank', 'noopener'); });
    }
    function renderPlanBanner() {
      var el = document.getElementById('planBanner');
      if (!el) return;
      var p = planInfo(), u = APP_STATE.currentUser || {};
      var boss = u.role === 'owner' || u.role === 'manager';
      var html = '', cls = '', msg = '', wa = '';
      if (p && p.status === 'expired') {
        cls = 'plan-banner danger';
        msg = 'Masa langganan toko ini sudah berakhir. Data tetap aman dan bisa dilihat, tetapi transaksi dan data baru tidak bisa disimpan sampai langganan diperpanjang.';
        if (u.role === 'owner') wa = planWaLink('Saya ingin memperpanjang langganan paket ' + p.plan_name + '.');
      } else if (p && p.status === 'grace' && boss) {
        cls = 'plan-banner warn';
        msg = 'Langganan paket ' + p.plan_name + ' berakhir pada ' + planDate(p.until) + '. Perpanjang sebelum ' + planDate(p.grace_until) + ' agar toko tetap bisa mencatat transaksi.';
        if (u.role === 'owner') wa = planWaLink('Saya ingin memperpanjang langganan paket ' + p.plan_name + '.');
      } else if (p && p.status === 'active' && p.until && u.role === 'owner' && (p.is_trial || p.days_left <= 7)) {
        cls = p.is_trial ? 'plan-banner info' : 'plan-banner warn';
        msg = (p.is_trial ? 'Masa coba paket ' + p.plan_name : 'Langganan paket ' + p.plan_name) +
          (p.days_left > 0 ? ': sisa ' + p.days_left + ' hari (sampai ' + planDate(p.until) + ').' : ': berakhir hari ini.');
        wa = planWaLink(p.is_trial ? 'Saya ingin berlangganan setelah masa coba.' : 'Saya ingin memperpanjang langganan paket ' + p.plan_name + '.');
      }
      if (msg) {
        html = '<div class="' + cls + '"><span>' + escapeHtml(msg) + '</span>' +
          (wa ? '<a class="btn btn-sm" href="' + escapeHtml(wa) + '" target="_blank" rel="noopener">' + (p.is_trial && p.status === 'active' ? 'Berlangganan' : 'Perpanjang') + '</a>' : '') + '</div>';
      }
      el.innerHTML = html;
    }

    /* ---------------------------------------------------------------------
       PENGUMUMAN PLATFORM & PEMBERITAHUAN VERSI BARU
       - Pengumuman ditulis pengelola platform di Kelola Toko, tampil sebagai pita di
         aplikasi semua toko dan di halaman masuk (bisa ditutup; muncul lagi bila isinya berubah).
       - version.json berisi versi aplikasi di server. Aplikasi yang sedang terbuka memeriksanya
         setiap 5 menit dan saat layar dibuka kembali; bila berbeda dari versi saat aplikasi
         dimuat, muncul tawaran "Muat Ulang" (tidak memuat ulang sendiri).
       --------------------------------------------------------------------- */
    function announceKey(a) { return a ? String(a.text || '') + '|' + String(a.until || '') : ''; }
    function renderAnnouncement(a) {
      if (arguments.length) APP_STATE.announcement = a || null;
      a = APP_STATE.announcement;
      var closed = false;
      try { closed = !!a && window.localStorage.getItem('barbersync_ann_closed') === announceKey(a); } catch (e) {}
      var html = '';
      if (a && a.text && !closed) {
        html = '<div class="plan-banner announce-banner ' + (a.level === 'warning' ? 'warn' : 'info') + '" role="status">' +
          '<span class="announce-text"><i data-lucide="megaphone" style="width:16px;height:16px;flex-shrink:0;"></i><span>' + escapeHtml(a.text) + '</span></span>' +
          '<button type="button" class="announce-close" onclick="closeAnnouncement()" aria-label="Tutup pengumuman" title="Tutup">&times;</button></div>';
      }
      ['announceBanner', 'loginAnnounce'].forEach(function(id) {
        var el = document.getElementById(id);
        if (el) el.innerHTML = html;
      });
      if (html && typeof lucide !== 'undefined') lucide.createIcons();
    }
    function closeAnnouncement() {
      try { window.localStorage.setItem('barbersync_ann_closed', announceKey(APP_STATE.announcement)); } catch (e) {}
      renderAnnouncement();
    }

    var UPDATE_STATE = { base: null, last: 0, version: '', snoozeUntil: 0 };
    function checkForUpdates() {
      UPDATE_STATE.last = Date.now();
      if (window.fetch) {
        fetch('version.json?t=' + Date.now(), { cache: 'no-store' })
          .then(function(r) { return r.ok ? r.json() : null; })
          .then(function(v) {
            if (!v || !v.version) return;
            if (UPDATE_STATE.base === null) { UPDATE_STATE.base = v.version; return; }
            if (v.version !== UPDATE_STATE.base) showUpdateBar(v);
          })
          .catch(function() {});
      }
      google.script.run
        .withSuccessHandler(function(a) { renderAnnouncement(a); })
        .withFailureHandler(function() {})
        .getAnnouncement();
    }
    function showUpdateBar(v) {
      if (UPDATE_STATE.version === v.version && Date.now() < UPDATE_STATE.snoozeUntil) return;
      UPDATE_STATE.version = v.version;
      var el = document.getElementById('updateBar');
      if (!el) {
        el = document.createElement('div');
        el.id = 'updateBar';
        el.className = 'update-bar';
        el.setAttribute('role', 'status');
        document.body.appendChild(el);
      }
      el.innerHTML = '<div class="update-text"><b>Versi baru BarberSync tersedia.</b>' +
          (v.note ? '<span>' + escapeHtml(v.note) + '</span>' : '<span>Muat ulang untuk memakai versi terbaru.</span>') + '</div>' +
        '<div class="update-acts">' +
          '<button type="button" class="btn btn-sm update-later" onclick="snoozeUpdateBar()">Nanti</button>' +
          '<button type="button" class="btn btn-primary btn-sm" onclick="applyAppUpdate()">Muat Ulang</button>' +
        '</div>';
      el.style.display = '';
    }
    function snoozeUpdateBar() {
      UPDATE_STATE.snoozeUntil = Date.now() + 30 * 60 * 1000; // tawarkan lagi 30 menit kemudian
      var el = document.getElementById('updateBar');
      if (el) el.style.display = 'none';
    }
    function applyAppUpdate() {
      var cart = (APP_STATE.pos && APP_STATE.pos.cart) || [];
      if (!cart.length) { window.location.reload(); return; }
      Swal.fire({
        icon: 'warning', title: 'Keranjang kasir belum selesai',
        text: 'Ada ' + cart.length + ' item di keranjang kasir. Item itu akan hilang bila aplikasi dimuat ulang sekarang.',
        showCancelButton: true, confirmButtonText: 'Muat ulang sekarang', cancelButtonText: 'Selesaikan dulu'
      }).then(function(res) { if (res.isConfirmed) window.location.reload(); });
    }
    function startUpdateChecks() {
      checkForUpdates();
      setInterval(checkForUpdates, 5 * 60 * 1000);
      document.addEventListener('visibilitychange', function() {
        if (document.visibilityState === 'visible' && Date.now() - UPDATE_STATE.last > 60 * 1000) checkForUpdates();
      });
    }

    function renderSidebarMenu() {
      var role = APP_STATE.currentUser ? APP_STATE.currentUser.role : 'barber';
      var navEl = document.getElementById('sidebarNav');
      
      var showLocked = role === 'owner';
      var allowedMenus = MENU_CONFIG.filter(function(m) { return hasModule(m.id) || (showLocked && hasModule(m.id, true)); });

      var sections = {};
      allowedMenus.forEach(function(m) {
        if (!sections[m.section]) sections[m.section] = [];
        sections[m.section].push(m);
      });

      var html = '';
      Object.keys(sections).forEach(function(sec) {
        html += '<div class="nav-section-label">' + escapeHtml(sec) + '</div>';
        sections[sec].forEach(function(item) {
          var activeClass = APP_STATE.activePage === item.id ? 'active' : '';
          var locked = !hasModule(item.id);
          html += '<button type="button" class="nav-item ' + activeClass + (locked ? ' nav-locked' : '') + '" onclick="' + (locked ? 'showPlanUpgrade' : 'navigateTo') + '(\'' + item.id + '\')"' + (locked ? ' title="Fitur paket ' + escapeHtml((planInfo().upgrade || {})[item.id] || '') + '"' : '') + '>' +
            '<i data-lucide="' + item.icon + '" style="width:19px;height:19px;flex-shrink:0;"></i>' +
            '<span class="nav-text">' + escapeHtml(item.label) + '</span>' +
            (locked ? '<i data-lucide="lock" class="nav-lock" style="width:14px;height:14px;flex-shrink:0;"></i>' : '') +
            (item.id === 'advances' ? '<span class="nav-badge" data-badge="advances"></span>' : '') +
          '</button>';
        });
      });

      var u = APP_STATE.currentUser || {};
      html += '<div class="nav-account"><div class="nav-section-label">Akun</div>' +
        '<div class="nav-user"><span class="nav-user-av">' + escapeHtml(String(u.name || '?').charAt(0).toUpperCase()) + '</span>' +
          '<span class="nav-text nav-user-meta"><b>' + escapeHtml(u.name || '') + '</b><small>' + escapeHtml(currentRoleLabel()) + '</small></span></div>' +
        '<button type="button" class="nav-item nav-logout" onclick="handleLogout()">' +
          '<i data-lucide="log-out" style="width:19px;height:19px;flex-shrink:0;"></i><span class="nav-text">Keluar</span></button></div>';

      navEl.innerHTML = html;
      renderPlanBanner();
      paintAdvanceBadge();
      maybeRefreshAdvances();
      renderBottomNav();
      if (typeof lucide !== 'undefined') lucide.createIcons();
      if (!navEl.__moreHook) { navEl.__moreHook = true; navEl.addEventListener('scroll', updateSidebarMoreHint); window.addEventListener('resize', updateSidebarMoreHint); }
      var act = navEl.querySelector('.nav-item.active');
      if (act) {
        var top = act.offsetTop - navEl.offsetTop, h = navEl.clientHeight;
        if (top < navEl.scrollTop + 8 || top + act.offsetHeight > navEl.scrollTop + h - 50) navEl.scrollTop = Math.max(0, top - h / 2);
      }
      updateSidebarMoreHint();
    }

    /* Tanda pudar di bawah sidebar bila masih ada menu di bawahnya */
    function updateSidebarMoreHint() {
      var el = document.getElementById('sidebarNav');
      if (el) el.classList.toggle('has-more', el.scrollTop + el.clientHeight < el.scrollHeight - 6);
    }

    function currentRoleLabel() {
      var el = document.getElementById('sidebarUserRole');
      return (el && el.textContent) || (APP_STATE.currentUser || {}).role || '';
    }

    /* Menu profil dari avatar (kanan atas) */
    function closeProfileMenu() {
      var m = document.getElementById('profileMenu');
      if (m) m.remove();
    }
    function toggleProfileMenu(ev) {
      if (ev) ev.stopPropagation();
      if (document.getElementById('profileMenu')) { closeProfileMenu(); return; }
      var u = APP_STATE.currentUser || {};
      var r = ev && ev.currentTarget ? ev.currentTarget.getBoundingClientRect() : { bottom: 60, right: window.innerWidth - 12 };
      var m = document.createElement('div');
      m.id = 'profileMenu';
      m.className = 'profile-menu';
      m.style.top = Math.round(r.bottom + 8) + 'px';
      m.style.right = Math.max(8, Math.round(window.innerWidth - r.right)) + 'px';
      m.innerHTML = '<div class="pm-name">' + escapeHtml(u.name || '') + '</div><div class="pm-role">' + escapeHtml(currentRoleLabel()) + '</div>' +
        (hasModule('shifts') ? '<button type="button" onclick="closeProfileMenu();navigateTo(\'shifts\')"><i data-lucide="clock"></i> Shift saya</button>' : '') +
        '<button type="button" onclick="closeProfileMenu();refreshAllData()"><i data-lucide="refresh-cw"></i> Sinkronkan data</button>' +
        (liveCanAskPermission() ? '<button type="button" onclick="closeProfileMenu();liveAskPermission(true)"><i data-lucide="bell-ring"></i> Aktifkan notifikasi</button>' : '') +
        '<button type="button" class="danger" onclick="closeProfileMenu();handleLogout()"><i data-lucide="log-out"></i> Keluar</button>';
      m.addEventListener('click', function(e) { e.stopPropagation(); });
      document.body.appendChild(m);
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }
    document.addEventListener('click', closeProfileMenu);

    /* =========================================================================
       PEMBARUAN LANGSUNG: cek booking baru & status shift tiap menit (ringan)
       ========================================================================= */
    var LIVE = { timer: null, busy: false, seen: null, last: 0, audio: null };
    var LIVE_INTERVAL_MS = 60000;
    var LIVE_PAGES = ['dashboard', 'booking', 'queue', 'shifts'];

    function liveMarkSeen(list) {
      if (!LIVE.seen) LIVE.seen = {};
      (list || []).forEach(function(a) { LIVE.seen[a.id] = 1; });
    }
    function startLiveUpdates() {
      if (LIVE.timer) clearInterval(LIVE.timer);
      LIVE.timer = setInterval(pollLiveUpdates, LIVE_INTERVAL_MS);
    }
    function stopLiveUpdates() {
      if (LIVE.timer) clearInterval(LIVE.timer);
      LIVE.timer = null; LIVE.seen = null; LIVE.busy = false;
      var box = document.getElementById('liveToast');
      if (box) box.remove();
    }
    document.addEventListener('visibilitychange', function() {
      if (!document.hidden && LIVE.timer && Date.now() - LIVE.last > 20000) pollLiveUpdates();
    });

    function pollLiveUpdates() {
      if (LIVE.busy || !APP_STATE.authToken || !APP_STATE.data) return;
      LIVE.busy = true; LIVE.last = Date.now();
      google.script.run
        .withSuccessHandler(function(r) { LIVE.busy = false; if (LIVE.timer && r) applyLiveUpdates(r); })
        .withFailureHandler(function(err) {
          LIVE.busy = false;
          if (err && (err.expired || /Sesi (berakhir|tidak valid)/i.test(String(err.message || err)))) stopLiveUpdates();
        })
        .getLiveUpdates(APP_STATE.authToken);
    }

    function liveSig(list) {
      return JSON.stringify((list || []).slice().sort(function(a, b) { return String(a.id) < String(b.id) ? -1 : 1; }));
    }
    function liveRelevantBooking(a) {
      if (a.type !== 'booking' || ['pending', 'confirmed', 'waiting'].indexOf(a.status) === -1) return false;
      var me = APP_STATE.currentUser || {};
      if (me.role !== 'barber') return true;
      var mine = getMyStaffRow();
      return !!mine && String(a.barber_id) === String(mine.id);
    }

    function applyLiveUpdates(r) {
      var d = APP_STATE.data;
      // jabatan hari ini berubah (pindah cabang tugas): menu dan data harus dimuat ulang
      if (r.myRole && APP_STATE.currentUser && r.myRole !== APP_STATE.currentUser.role) {
        if (liveSafeToRender()) {
          APP_STATE.syncToast = 'Peran Anda di cabang ini: ' + staffRoleLabel(r.myRole) + '.';
          refreshAllData(false);
        }
        return;
      }
      var since = String(r.sinceDate || '').slice(0, 10);
      if (!since) return;
      var inRange = function(v) { return String(v || '').slice(0, 10) >= since; };
      var oldA = (d.appointments || []).filter(function(a) { return inRange(a.appointment_date); });
      var oldS = (d.barberShifts || []).filter(function(x) { return inRange(x.shift_date); });
      var newA = r.appointments || [], newS = r.barberShifts || [];
      var changed = liveSig(oldA) !== liveSig(newA) || liveSig(oldS) !== liveSig(newS);
      if (r.openShifts && liveSig(d.openShifts) !== liveSig(r.openShifts)) {
        d.openShifts = r.openShifts;
        changed = true;
      }

      var custIdx = {};
      (d.customers || []).forEach(function(c, i) { custIdx[c.id] = i; });
      (r.customers || []).forEach(function(c) {
        if (custIdx[c.id] != null) d.customers[custIdx[c.id]] = c; else d.customers.push(c);
      });
      if (changed) {
        d.appointments = (d.appointments || []).filter(function(a) { return !inRange(a.appointment_date); }).concat(newA);
        d.barberShifts = (d.barberShifts || []).filter(function(x) { return !inRange(x.shift_date); }).concat(newS);
      }
      if (syncMyBranch(r)) changed = true;
      if (r.serverDate && r.serverDate !== d.serverDate) {
        d.serverDate = r.serverDate;
        var hb = document.getElementById('headerDateBadge');
        if (hb) hb.textContent = r.serverDate;
        changed = true;
      }

      var fresh = LIVE.seen ? newA.filter(function(a) { return !LIVE.seen[a.id] && liveRelevantBooking(a); }) : [];
      liveMarkSeen(newA);
      updateNotifDot();
      if (fresh.length && hasModule('booking')) liveNotify(fresh);
      if (changed && LIVE_PAGES.indexOf(APP_STATE.activePage) !== -1 && liveSafeToRender()) {
        var y = window.scrollY;
        renderActivePage();
        window.scrollTo(0, y);
      }
    }

    /* Jangan render ulang saat pengguna sedang mengisi form / membuka jendela */
    function liveSafeToRender() {
      if (typeof Swal !== 'undefined' && Swal.isVisible && Swal.isVisible()) return false;
      if (document.querySelector('.modal-overlay:not(.hidden), #profileMenu')) return false;
      var ae = document.activeElement;
      if (ae && /^(INPUT|TEXTAREA|SELECT)$/.test(ae.tagName)) return false;
      return true;
    }

    function liveBookingLine(a) {
      var dt = String(a.appointment_date || '').slice(0, 10);
      var parts = [getCustomerName(a.customer_id)];
      parts.push((typeof shortDate === 'function' ? shortDate(dt) : dt) + (a.appointment_time ? ' ' + String(a.appointment_time).slice(0, 5) : ''));
      if (a.barber_id) parts.push(getBarberName(a.barber_id));
      return parts.join(' · ');
    }

    function liveNotify(list) {
      var title = list.length > 1 ? list.length + ' booking baru' : 'Booking baru';
      var lines = list.slice(0, 3).map(liveBookingLine);
      if (list.length > 3) lines.push('+' + (list.length - 3) + ' lainnya');
      liveBeep();
      var box = document.getElementById('liveToast');
      if (!box) { box = document.createElement('div'); box.id = 'liveToast'; box.className = 'live-toast'; document.body.appendChild(box); }
      box.innerHTML =
        '<div class="lt-ic"><i data-lucide="calendar-plus"></i></div>' +
        '<div class="lt-body"><b>' + escapeHtml(title) + '</b>' + lines.map(function(l) { return '<span>' + escapeHtml(l) + '</span>'; }).join('') + '</div>' +
        '<div class="lt-acts"><button type="button" class="btn btn-primary btn-sm" onclick="liveCloseToast();navigateTo(\'booking\')">Lihat</button>' +
        '<button type="button" class="lt-x" onclick="liveCloseToast()" aria-label="Tutup"><i data-lucide="x"></i></button></div>';
      box.classList.add('show');
      if (typeof lucide !== 'undefined') lucide.createIcons();
      clearTimeout(LIVE.toastTimer);
      LIVE.toastTimer = setTimeout(liveCloseToast, 30000);
      try {
        if ('Notification' in window && Notification.permission === 'granted') {
          var n = new Notification(title, { body: lines.join('\n'), tag: 'bs-booking', renotify: true });
          n.onclick = function() { window.focus(); liveCloseToast(); navigateTo('booking'); n.close(); };
        }
      } catch (e) {}
    }
    function liveCloseToast() {
      var box = document.getElementById('liveToast');
      if (box) box.classList.remove('show');
    }

    /* Bunyi pendek (tanpa file suara). Browser mengizinkan setelah ada sentuhan/klik pertama. */
    function liveAudioCtx() {
      var AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) return null;
      if (!LIVE.audio) { try { LIVE.audio = new AC(); } catch (e) { return null; } }
      return LIVE.audio;
    }
    document.addEventListener('pointerdown', function unlockLiveAudio() {
      var c = liveAudioCtx();
      if (c && c.state === 'suspended') c.resume();
      document.removeEventListener('pointerdown', unlockLiveAudio);
    });
    function liveBeep() {
      var c = liveAudioCtx();
      if (!c) return;
      try {
        if (c.state === 'suspended') c.resume();
        [0, 0.18].forEach(function(t, i) {
          var o = c.createOscillator(), g = c.createGain();
          o.type = 'sine'; o.frequency.value = i ? 1175 : 880;
          g.gain.setValueAtTime(0.0001, c.currentTime + t);
          g.gain.exponentialRampToValueAtTime(0.25, c.currentTime + t + 0.02);
          g.gain.exponentialRampToValueAtTime(0.0001, c.currentTime + t + 0.16);
          o.connect(g); g.connect(c.destination);
          o.start(c.currentTime + t); o.stop(c.currentTime + t + 0.18);
        });
      } catch (e) {}
    }

    function liveCanAskPermission() {
      return 'Notification' in window && Notification.permission === 'default' && hasModule('booking');
    }
    function liveAskPermission(explicit) {
      if (!('Notification' in window)) { if (explicit) showToast('info', 'Browser ini tidak mendukung notifikasi.'); return; }
      if (Notification.permission === 'default') {
        try {
          Notification.requestPermission().then(function(p) {
            if (p === 'granted') showToast('success', 'Notifikasi booking aktif.');
            else if (explicit) showToast('info', 'Notifikasi tidak diizinkan di browser ini.');
          });
        } catch (e) {}
      } else if (explicit) {
        showToast('info', Notification.permission === 'granted' ? 'Notifikasi sudah aktif.' : 'Notifikasi diblokir. Izinkan lewat pengaturan situs di browser.');
      }
    }

    /* Tabel -> kartu di HP: beri label kolom pada setiap sel (CSS yang menata) */
    function cardifyTables(root) {
      (root || document).querySelectorAll('table.data-table').forEach(function(tb) {
        var heads = [].map.call(tb.querySelectorAll('thead th'), function(th) { return th.textContent.trim(); });
        if (!heads.length) return;
        tb.classList.add('tbl-cards');
        tb.querySelectorAll('tbody tr').forEach(function(tr) {
          var col = 0;
          [].forEach.call(tr.children, function(td) {
            if (td.tagName !== 'TD' || td.hasAttribute('data-tc')) { col += td.colSpan || 1; return; }
            td.setAttribute('data-tc', '1');
            if (td.colSpan > 1) { td.classList.add('tc-full'); col += td.colSpan; return; }
            var label = heads[col] || '';
            col++;
            td.setAttribute('data-label', label);
            if (/^aksi$/i.test(label)) { td.classList.add('tc-act'); return; }
            var v = document.createElement('span');
            v.className = 'tc-v';
            while (td.firstChild) v.appendChild(td.firstChild);
            td.appendChild(v);
            if (!v.textContent.trim() && !v.querySelector('input,select,button,img,svg,i')) td.classList.add('tc-empty');
          });
        });
      });
    }
    (function() {
      var mc = document.getElementById('mainContent');
      if (!mc || typeof MutationObserver === 'undefined') return;
      var pending = false;
      new MutationObserver(function() {
        if (pending) return;
        pending = true;
        Promise.resolve().then(function() { pending = false; cardifyTables(mc); });
      }).observe(mc, { childList: true, subtree: true });
    })();

    function renderBottomNav() {
      var el = document.getElementById('bottomNav');
      if (!el) return;
      var cand = [
        { id: 'dashboard', label: 'Beranda', icon: 'house' },
        { id: 'pos', label: 'Kasir', icon: 'shopping-bag' },
        { id: 'shifts', label: 'Shift', icon: 'clock' },
        { id: 'transactions', label: 'Riwayat', icon: 'receipt-text' },
        { id: 'booking', label: 'Booking', icon: 'calendar-check' },
        { id: 'queue', label: 'Antrean', icon: 'list-ordered' },
        { id: 'reports', label: 'Laporan', icon: 'chart-column' },
        { id: 'commissions', label: 'Komisi', icon: 'wallet' },
        { id: 'customers', label: 'Pelanggan', icon: 'users' },
        { id: 'schedule', label: 'Jadwal', icon: 'calendar-clock' }
      ].filter(function(m) { return hasModule(m.id); }).slice(0, 4);
      var h = cand.map(function(m) {
        return '<button type="button" class="' + (APP_STATE.activePage === m.id ? 'active' : '') + '" onclick="navigateTo(\'' + m.id + '\')">' +
          '<i data-lucide="' + m.icon + '"></i><span>' + m.label + '</span></button>';
      }).join('');
      var inMore = cand.every(function(m) { return m.id !== APP_STATE.activePage; });
      h += '<button type="button" class="' + (inMore ? 'active' : '') + '" onclick="toggleMobileSidebar()"><i data-lucide="layout-grid"></i><span>Lainnya</span></button>';
      el.style.gridTemplateColumns = 'repeat(' + (cand.length + 1) + ', 1fr)';
      el.innerHTML = h;
      updateNotifDot();
    }

    function pendingBookingCount() {
      var today = (APP_STATE.data && APP_STATE.data.serverDate) || '';
      return ((APP_STATE.data && APP_STATE.data.appointments) || []).filter(function(a) {
        return a.type === 'booking' && String(a.appointment_date) >= today && ['pending', 'waiting'].indexOf(a.status) !== -1;
      }).length;
    }

    function updateNotifDot() {
      var n = hasModule('booking') ? pendingBookingCount() : 0;
      var txt = n > 9 ? '9+' : String(n);
      ['notifDot', 'notifDotDesk'].forEach(function(id) {
        var d = document.getElementById(id);
        if (d) { d.textContent = txt; d.classList.toggle('hidden', !(n > 0)); }
      });
      document.querySelectorAll('#sidebarNav .nav-item, #bottomNav button').forEach(function(b) {
        if (String(b.getAttribute('onclick') || '').indexOf("navigateTo('booking')") === -1) return;
        var c = b.querySelector('.nav-count');
        if (!(n > 0)) { if (c) c.remove(); return; }
        if (!c) { c = document.createElement('span'); c.className = 'nav-count'; b.appendChild(c); }
        c.textContent = txt;
      });
    }

    function openNotifTarget() {
      liveAskPermission();
      if (hasModule('booking')) navigateTo('booking');
      else if (hasModule('queue')) navigateTo('queue');
      else showToast('info', 'Tidak ada notifikasi baru.');
    }

    function navigateTo(pageId) {
      if (pageId !== 'settings' && settingsDirty()) {
        Swal.fire({ title: 'Keluar tanpa menyimpan?', text: 'Perubahan di Pengaturan Toko belum disimpan dan akan hilang.', icon: 'warning', showCancelButton: true, reverseButtons: true,
          confirmButtonText: 'Ya, keluar', cancelButtonText: 'Tetap di sini' }).then(function(res) {
          if (res.isConfirmed) { APP_STATE.setDirty = {}; navigateTo(pageId); }
        });
        return;
      }
      if (pageId !== 'permissions' && permDirty()) {
        Swal.fire({ title: 'Keluar tanpa menyimpan?', text: 'Perubahan hak akses belum disimpan dan akan hilang.', icon: 'warning', showCancelButton: true, reverseButtons: true,
          confirmButtonText: 'Ya, keluar', cancelButtonText: 'Tetap di sini' }).then(function(res) {
          if (res.isConfirmed) { APP_STATE.permDraft = null; navigateTo(pageId); }
        });
        return;
      }
      var target = MENU_CONFIG.find(function(m) { return m.id === pageId; });
      
      var hasAccess = hasModule(pageId);

      if (target && !hasAccess && hasModule(pageId, true)) {
        showPlanUpgrade(pageId);
        return;
      }
      if (!target || !hasAccess) {
        showToast('warning', 'Anda tidak memiliki akses ke modul tersebut.');
        return;
      }

      if (APP_STATE.pos) APP_STATE.pos.sheetOpen = false;
      document.body.classList.remove('pos-sheet-lock');
      APP_STATE.activePage = pageId;
      document.getElementById('pageTitle').textContent = target.label;
      document.getElementById('pageSubtitle').textContent = target.subtitle;
      var tt = document.getElementById('topbarTitle'); if (tt) tt.textContent = target.label;
      closeProfileMenu();
      renderSidebarMenu();
      closeMobileSidebar();
      renderActivePage();
      playPageEnter();
    }

    // Animasi saat pindah menu. Kelasnya dilepas lagi agar render ulang biasa
    // (mis. keranjang kasir berubah) tidak ikut beranimasi.
    function playPageEnter() {
      var main = document.getElementById('mainContent');
      if (!main) return;
      main.classList.remove('page-enter');
      void main.offsetWidth;
      main.classList.add('page-enter');
      clearTimeout(playPageEnter._t);
      playPageEnter._t = setTimeout(function() { main.classList.remove('page-enter'); }, 700);
      window.scrollTo(0, 0);
    }

    function installBranchBars() {
      ['renderDashboard', 'renderPosPage', 'renderTransactionsPage', 'renderShiftsPage', 'renderBookingPage', 'renderQueuePage', 'renderReportsPage', 'renderCommissionsPage', 'renderAdvancesPage', 'renderExpensesPage', 'renderProductsPage'].forEach(function(n) {
        var f = window[n];
        if (typeof f === 'function' && !f.__branchBar) { window[n] = withBranchBar(f); window[n].__branchBar = true; }
      });
    }

    function applyChartTheme() {
      if (typeof Chart === 'undefined' || Chart.__bsTheme) return;
      Chart.__bsTheme = true;
      Chart.defaults.font.family = "'Poppins', sans-serif";
      Chart.defaults.color = '#6B7690';
      Chart.defaults.borderColor = '#EDF1F7';
    }

    function renderActivePage() {
      applyChartTheme();
      installBranchBars();
      Object.keys(APP_STATE.charts).forEach(function(key) {
        if (APP_STATE.charts[key]) {
          APP_STATE.charts[key].destroy();
          delete APP_STATE.charts[key];
        }
      });

      var page = APP_STATE.activePage;
      if (page === 'dashboard') renderDashboard();
      else if (page === 'pos') renderPosPage();
      else if (page === 'transactions') renderTransactionsPage();
      else if (page === 'shifts') renderShiftsPage();
      else if (page === 'attendance') renderAttendancePage();
      else if (page === 'booking') renderBookingPage();
      else if (page === 'queue') renderQueuePage();
      else if (page === 'schedule') renderSchedulePage();
      else if (page === 'branches') renderBranchesPage();
      else if (page === 'customers') renderCustomersPage();
      else if (page === 'barbers') renderBarbersPage();
      else if (page === 'services') renderServicesPage();
      else if (page === 'products') renderProductsPage();
      else if (page === 'commissions') renderCommissionsPage();
      else if (page === 'expenses') renderExpensesPage();
      else if (page === 'advances') renderAdvancesPage();
      else if (page === 'reports') renderReportsPage();
      else if (page === 'permissions') renderPermissionsPage();
      else if (page === 'settings') renderSettingsPage();
      else if (page === 'platform') renderPlatformPage();

      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    /* =========================================================================
       ABSENSI & UANG HARIAN (aturan toko, jadwal bulanan per barber, rekap bulanan)
       Perhitungan status & uang harian dilakukan di database (attendance_month).
       ========================================================================= */
    var ATT_STATUS = {
      on_time: { label: 'Tepat waktu', cls: 'badge-green' },
      light: { label: 'Telat ringan', cls: 'badge-amber' },
      light_over: { label: 'Telat ringan (lewat toleransi)', cls: 'badge-red' },
      late: { label: 'Telat', cls: 'badge-red' },
      absent: { label: 'Tidak hadir', cls: 'badge-red' },
      off: { label: 'Libur', cls: 'badge-gray' },
      sick: { label: 'Sakit', cls: 'badge-blue' },
      pending: { label: 'Sedang bertugas', cls: 'badge-blue' },
      upcoming: { label: 'Belum tiba', cls: 'badge-gray' },
      unscheduled: { label: 'Di luar jadwal', cls: 'badge-gray' }
    };
    var ATT_WD = ['Min', 'Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab'];

    function attState() {
      if (!APP_STATE.att) APP_STATE.att = { tab: 'recap', month: '', barber: '', rosterBarber: '', draft: null };
      var a = APP_STATE.att;
      var cur = (APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10)).slice(0, 7);
      if (!a.month) a.month = cur;
      return a;
    }
    function attCanManage() { var r = (APP_STATE.currentUser || {}).role; return r === 'owner' || r === 'manager'; }
    function attIsOwner() { return (APP_STATE.currentUser || {}).role === 'owner'; }
    function attMonthDays(month) {
      var p = month.split('-'), n = new Date(Date.UTC(Number(p[0]), Number(p[1]), 0)).getUTCDate(), out = [];
      for (var i = 1; i <= n; i++) out.push(month + '-' + (i < 10 ? '0' : '') + i);
      return out;
    }
    function attWd(date) { return new Date(String(date).slice(0, 10) + 'T00:00:00Z').getUTCDay(); }
    function attDayLabel(date) { return ATT_WD[attWd(date)] + ' ' + Number(String(date).slice(8, 10)); }
    function attStaffList() {
      return (APP_STATE.data.barbers || []).filter(function(b) { return (b.staff_role || 'barber') !== 'cashier' && !b.archived_at; });
    }
    function attErrBox(err) {
      return '<div class="card" style="color:var(--danger);">Gagal memuat: ' + escapeHtml((err && err.message) || String(err)) + '</div>';
    }

    function setAttTab(t) { attState().tab = t; attState().barber = ''; renderAttendancePage(); }
    function shiftAttMonth(n) {
      var a = attState(), p = a.month.split('-'), d = new Date(Date.UTC(Number(p[0]), Number(p[1]) - 1 + n, 1));
      a.month = d.toISOString().slice(0, 7); a.draft = null; renderAttendancePage();
    }
    function setAttMonth(m) { if (/^\d{4}-\d{2}$/.test(m || '')) { attState().month = m; attState().draft = null; renderAttendancePage(); } }
    function openAttBarber(id) { attState().barber = id; renderAttendancePage(); window.scrollTo(0, 0); }

    function renderAttendancePage() {
      var a = attState();
      var owner = attIsOwner();
      var on = (APP_STATE.data.settings || {}).att_enabled === 'true';
      if (a.tab === 'rules' && !owner) a.tab = 'recap';
      var tabBtn = function(id, label) {
        return '<button type="button" class="' + (a.tab === id ? 'on' : '') + '" aria-pressed="' + (a.tab === id) + '" onclick="setAttTab(\'' + id + '\')">' + label + '</button>';
      };
      var html = '<div class="pr-tabs" role="group" aria-label="Bagian absensi">' +
          tabBtn('recap', 'Rekap') + tabBtn('roster', 'Jadwal Bulanan') + (owner ? tabBtn('rules', 'Aturan') : '') +
        '</div>';
      if (!on && owner && a.tab !== 'rules') {
        html += '<div class="att-off"><i data-lucide="info"></i><div>Absensi & uang harian belum dinyalakan, jadi uang harian belum masuk gaji. Atur jenis shift dan nominalnya di tab <b>Aturan</b>, lalu nyalakan.</div></div>';
      }
      if (a.tab !== 'rules') {
        html += '<div class="card" style="margin-bottom:16px;"><div class="pr-head">' +
          '<div><div class="pr-eyebrow">Periode</div><div class="pr-month">' + escapeHtml(payrollMonthLabel(a.month)) + '</div></div>' +
          '<div class="pr-nav">' +
            '<button type="button" class="square-btn" style="width:42px;height:42px;" onclick="shiftAttMonth(-1)" aria-label="Bulan sebelumnya"><i data-lucide="chevron-left" style="width:18px;height:18px;"></i></button>' +
            '<input type="month" class="form-control" style="width:auto;min-height:42px;" value="' + a.month + '" onchange="setAttMonth(this.value)">' +
            '<button type="button" class="square-btn" style="width:42px;height:42px;" onclick="shiftAttMonth(1)" aria-label="Bulan berikutnya"><i data-lucide="chevron-right" style="width:18px;height:18px;"></i></button>' +
          '</div></div></div>';
      }
      html += '<div id="attBody"><div class="card" style="text-align:center;color:var(--text-muted);padding:32px;">Memuat...</div></div>';
      document.getElementById('mainContent').innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();

      if (a.tab === 'rules') return drawAttRules();
      if (a.tab === 'roster') return loadAttRoster();
      loadAttRecap();
    }

    function attPaint(html) {
      var box = document.getElementById('attBody');
      if (!box || APP_STATE.activePage !== 'attendance') return;
      box.innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    /* ---------- Rekap ---------- */
    function loadAttRecap() {
      var a = attState(), month = a.month, manage = attCanManage();
      var bid = manage ? a.barber : '';
      google.script.run
        .withSuccessHandler(function(res) {
          if (attState().month !== month || attState().tab !== 'recap') return;
          if (manage && !bid) attPaint(attRecapListHtml(res));
          else attPaint(attRecapDetailHtml(res, (res.barbers || [])[0]));
          var b = (res.barbers || [])[0];
          if ((!manage || bid) && b) loadAttEdits(month, b.barber_id);
        })
        .withFailureHandler(function(err) { attPaint(attErrBox(err)); })
        .attendanceMonth(APP_STATE.authToken, month, bid || null);
    }

    function attWarnHtml(s) {
      var w = [];
      if (s.warn_not_on_time) w.push('Tidak tepat waktu ' + s.not_on_time + ' kali (batas ' + s.offtime_limit + ' kali): pertimbangkan bonus hangus & teguran tertulis.');
      if (s.warn_leave) w.push('Libur ' + s.off_days + ' hari, melebihi jatah ' + s.leave_quota + ' hari (lebih ' + s.leave_over + ' hari).');
      if (!w.length) return '';
      return '<div class="att-warn"><i data-lucide="alert-triangle"></i><div>' + w.map(escapeHtml).join('<br>') + '<div class="att-warn-sub">Owner yang memutuskan tindak lanjutnya; aplikasi tidak memotong bonus otomatis.</div></div></div>';
    }

    function attRecapListHtml(res) {
      var list = (res.barbers || []).filter(function(b) { return (b.staff_role || 'barber') !== 'cashier' || Number(b.summary.scheduled_days) > 0; });
      if (!list.length) return '<div class="card" style="text-align:center;color:var(--text-muted);padding:28px;">Belum ada data barber.</div>';
      var total = list.reduce(function(t, b) { return t + Number(b.summary.allowance_total || 0); }, 0);
      var warn = list.filter(function(b) { return b.summary.warn_not_on_time || b.summary.warn_leave; }).length;
      var html = '<div class="kpi-grid shift-kpi" style="margin-bottom:16px;">' +
          '<div class="card kpi-card dark"><div class="kpi-label">Total uang harian</div><div class="kpi-val">' + formatRupiah(total) + '</div></div>' +
          '<div class="card kpi-card"><div class="kpi-label">Barber diberi peringatan</div><div class="kpi-val"' + (warn ? ' style="color:var(--danger);"' : '') + '>' + warn + '</div></div>' +
        '</div>';
      html += list.map(function(b) {
        var s = b.summary || {};
        var none = Number(s.scheduled_days) === 0 && Number(s.off_days) === 0 && Number(s.sick_days) === 0;
        return '<button type="button" class="card att-card' + (s.warn_not_on_time || s.warn_leave ? ' warn' : '') + '" onclick="openAttBarber(\'' + b.barber_id + '\')">' +
          '<div class="att-card-head"><div><div class="att-name">' + escapeHtml(b.name) + '</div>' +
            (none ? '<div class="att-sub">Belum ada jadwal bulanan</div>' : '<div class="att-sub">Hadir ' + s.present_days + ' dari ' + s.scheduled_days + ' hari terjadwal</div>') +
          '</div><div class="att-money">' + formatRupiah(s.allowance_total) + '<small>uang harian</small></div></div>' +
          (none ? '' : '<div class="att-chips">' +
            '<span>Tepat waktu <b>' + s.on_time + '</b></span>' +
            '<span>Telat ringan <b>' + s.light_total + '</b> <small>(' + s.light_tolerated + ' ditoleransi)</small></span>' +
            '<span class="' + (s.warn_not_on_time ? 'bad' : '') + '">Tidak tepat waktu <b>' + s.not_on_time + '</b></span>' +
            '<span class="' + (s.warn_leave ? 'bad' : '') + '">Libur <b>' + s.off_days + '/' + s.leave_quota + '</b></span>' +
            (Number(s.sick_days) ? '<span>Sakit <b>' + s.sick_days + '</b></span>' : '') +
            (Number(s.no_checkout) ? '<span class="bad">Lupa tutup shift <b>' + s.no_checkout + '</b></span>' : '') +
          '</div>') +
          attWarnHtml(s) +
        '</button>';
      }).join('');
      return html;
    }

    function attTimeRange(d) {
      if (d.kind !== 'shift') return '';
      return escapeHtml(d.shift_code) + ' &middot; ' + escapeHtml(d.start_time) + '&ndash;' + escapeHtml(d.end_time) +
        (d.break_start ? ' <span class="att-break">istirahat ' + escapeHtml(d.break_start) + '&ndash;' + escapeHtml(d.break_end) + (Number(d.break_minutes) ? ' (' + Math.round(d.break_minutes / 6) / 10 + ' jam)' : '') + '</span>' : '');
    }

    function attRecapDetailHtml(res, b) {
      var manage = attCanManage();
      if (!b) return '<div class="card">Akun Anda belum terhubung ke data barber/staf. Hubungi Owner.</div>';
      var s = b.summary || {}, cfg = res.settings || {};
      var back = manage ? '<button type="button" class="btn btn-secondary" style="margin-bottom:12px;" onclick="openAttBarber(\'\')"><i data-lucide="arrow-left" style="width:16px;height:16px;"></i> Semua barber</button>' : '';
      var html = back +
        '<div class="card" style="margin-bottom:16px;">' +
          '<div class="att-card-head"><div><div class="att-name" style="font-size:1.1rem;">' + escapeHtml(b.name) + '</div><div class="att-sub">Rekap ' + escapeHtml(payrollMonthLabel(res.month)) + '</div></div>' +
          '<div class="att-money">' + formatRupiah(s.allowance_total) + '<small>' + s.allowance_days + ' hari dapat uang harian</small></div></div>' +
          '<div class="att-grid">' +
            '<div><span>Hari terjadwal</span><b>' + s.scheduled_days + '</b></div>' +
            '<div><span>Hadir</span><b>' + s.present_days + '</b></div>' +
            '<div class="' + (s.warn_leave ? 'bad' : '') + '"><span>Libur dipakai</span><b>' + s.off_days + ' / ' + s.leave_quota + '</b></div>' +
            '<div><span>Sakit</span><b>' + s.sick_days + '</b></div>' +
            '<div><span>Tepat waktu</span><b>' + s.on_time + '</b></div>' +
            '<div><span>Telat ringan</span><b>' + s.light_total + ' <small>(' + s.light_tolerated + ' ditoleransi)</small></b></div>' +
            '<div><span>Telat</span><b>' + s.late + '</b></div>' +
            '<div><span>Tidak hadir</span><b>' + s.absent + '</b></div>' +
            '<div class="' + (s.warn_not_on_time ? 'bad' : '') + '"><span>Tidak tepat waktu</span><b>' + s.not_on_time + '</b></div>' +
            (Number(s.unscheduled_worked) ? '<div><span>Masuk di luar jadwal</span><b>' + s.unscheduled_worked + '</b></div>' : '') +
          '</div>' +
          attWarnHtml(s) +
          '<details class="pr-how" style="margin-top:10px;"><summary><i data-lucide="info" style="width:14px;height:14px;"></i> Aturan yang berlaku</summary><div class="pr-note">' +
            'Telat 1&ndash;' + cfg.light_max + ' menit = telat ringan (' + cfg.light_tolerance + ' kali pertama per bulan hanya dicatat). ' +
            'Telat ' + (Number(cfg.light_max) + 1) + '&ndash;' + cfg.late_max + ' menit = telat. Lebih dari ' + cfg.late_max + ' menit atau tidak absen tanpa izin = tidak hadir. ' +
            'Pelanggaran = menit telat + menit pulang cepat. Uang harian ' + formatRupiah(b.daily_allowance == null ? cfg.daily_allowance : b.daily_allowance) + ' untuk tepat waktu & telat ringan yang ditoleransi; dibayar bersama gaji, terpisah dari omzet dan bagi hasil. ' +
            'Hari tanpa jadwal bulanan tidak mendapat uang harian. Hari lupa tutup shift belum mendapat uang harian sampai jam pulangnya dikoreksi.' +
          '</div></details>' +
        '</div>';
      var days = b.days || [];
      var rows = days.filter(function(d) { return d.kind || d.check_in; }).map(function(d) {
        var st = ATT_STATUS[d.status] || { label: d.status, cls: 'badge-gray' };
        var times = d.check_in ? 'Masuk ' + escapeHtml(d.check_in) + ' &middot; Pulang ' + (d.check_out ? escapeHtml(d.check_out) : (d.no_checkout ? '<b style="color:var(--danger);">lupa tutup shift</b>' : '&ndash;')) : '';
        var viol = [];
        if (Number(d.late_min) > 0) viol.push('telat ' + d.late_min + ' mnt');
        if (Number(d.early_min) > 0) viol.push('pulang cepat ' + d.early_min + ' mnt');
        return '<div class="att-day' + (d.day === res.today ? ' today' : '') + '">' +
          '<div class="att-day-date">' + attDayLabel(d.day) + '</div>' +
          '<div class="att-day-main">' +
            '<div class="att-day-top"><span class="badge ' + st.cls + '">' + escapeHtml(st.label) + (d.status === 'light' || d.status === 'light_over' ? ' ke-' + d.light_seq : '') + '</span>' +
              (d.corrected ? '<span class="badge badge-gray">dikoreksi</span>' : '') +
              (Number(d.allowance) > 0 ? '<span class="att-allow">+' + formatRupiah(d.allowance) + '</span>' : '') + '</div>' +
            (d.kind === 'shift' ? '<div class="att-day-line">' + attTimeRange(d) + '</div>' : '') +
            (times ? '<div class="att-day-line">' + times + (viol.length ? ' <span class="att-viol">(' + viol.join(' + ') + ' = ' + d.violation_min + ' mnt)</span>' : '') + '</div>' : '') +
            (d.note ? '<div class="att-day-line muted">' + escapeHtml(d.note) + '</div>' : '') +
          '</div></div>';
      }).join('');
      html += '<div class="card" style="padding:8px 16px;margin-bottom:16px;"><h3 style="font-size:1rem;font-weight:800;margin:8px 0;">Absensi Harian</h3>' +
        (rows || '<div style="text-align:center;color:var(--text-muted);padding:18px;">Belum ada jadwal bulanan atau absen di bulan ini.</div>') + '</div>';
      html += '<div class="card" style="padding:8px 16px;"><h3 style="font-size:1rem;font-weight:800;margin:8px 0;">Riwayat Koreksi Jam</h3><div id="attEdits" style="color:var(--text-muted);font-size:0.85rem;padding:6px 0 12px;">Memuat...</div></div>';
      return html;
    }

    function loadAttEdits(month, bid) {
      google.script.run
        .withSuccessHandler(function(list) {
          var box = document.getElementById('attEdits');
          if (!box) return;
          list = list || [];
          box.innerHTML = list.length ? list.map(function(e) {
            var oldT = (e.old_open || '-') + '–' + (e.old_close || '-'), newT = (e.new_open || '-') + '–' + (e.new_close || '-');
            return '<div class="att-edit"><div><b>' + escapeHtml(shortDate(e.new_date || e.old_date)) + '</b>: ' + escapeHtml(oldT) + ' &rarr; ' + escapeHtml(newT) + '</div>' +
              '<div>Alasan: ' + escapeHtml(e.reason) + '</div>' +
              '<div class="muted">Oleh ' + escapeHtml(e.edited_by || '-') + ' &middot; ' + escapeHtml(e.edited_at) + '</div></div>';
          }).join('') : 'Tidak ada koreksi jam di bulan ini.';
        })
        .withFailureHandler(function() { var box = document.getElementById('attEdits'); if (box) box.textContent = 'Gagal memuat riwayat koreksi.'; })
        .shiftEditHistory(APP_STATE.authToken, month, bid);
    }

    /* ---------- Jadwal bulanan ---------- */
    function loadAttRoster() {
      var a = attState(), month = a.month;
      google.script.run
        .withSuccessHandler(function(res) {
          if (attState().month !== month || attState().tab !== 'roster') return;
          a.roster = res;
          attPaint(attRosterHtml());
        })
        .withFailureHandler(function(err) { attPaint(attErrBox(err)); })
        .rosterMonth(APP_STATE.authToken, month);
    }

    function attRosterBarber() {
      var a = attState(), mine = getMyStaffRow();
      if (!attCanManage()) return mine ? mine.id : '';
      var list = attStaffList();
      if (!list.some(function(b) { return b.id === a.rosterBarber; })) a.rosterBarber = list[0] ? list[0].id : '';
      return a.rosterBarber;
    }
    function onAttRosterBarber(sel) {
      var a = attState();
      if (a.draft && a.draft.dirty && !confirm('Perubahan jadwal barber ini belum disimpan. Tinggalkan?')) { sel.value = a.rosterBarber; return; }
      a.rosterBarber = sel.value; a.draft = null; attPaint(attRosterHtml());
    }

    function attDraftFor(bid) {
      var a = attState();
      if (a.draft && a.draft.bid === bid && a.draft.month === a.month) return a.draft;
      var days = {};
      ((a.roster && a.roster.rows) || []).forEach(function(r) {
        if (r.barber_id === bid) days[String(r.date).slice(0, 10)] = { kind: r.kind, code: r.shift_code || '', note: r.note || '', r: r };
      });
      a.draft = { bid: bid, month: a.month, days: days, orig: JSON.stringify(days), dirty: false };
      return a.draft;
    }

    function attRosterHtml() {
      var a = attState(), owner = attIsOwner(), bid = attRosterBarber();
      if (!bid) return '<div class="card">' + (attCanManage() ? 'Belum ada data barber.' : 'Akun Anda belum terhubung ke data barber/staf. Hubungi Owner.') + '</div>';
      var cfg = (a.roster && a.roster.settings) || {}, types = cfg.shift_types || [];
      var dr = attDraftFor(bid);
      var today = APP_STATE.data.serverDate || '';
      var picker = attCanManage() ? '<div class="form-group" style="max-width:320px;"><label class="form-label">' + (owner ? 'Atur jadwal untuk' : 'Lihat jadwal') + '</label><select class="form-control" onchange="onAttRosterBarber(this)">' +
        attStaffList().map(function(b) { return '<option value="' + b.id + '"' + (b.id === bid ? ' selected' : '') + '>' + escapeHtml(b.name) + '</option>'; }).join('') + '</select></div>' : '';
      var cnt = { shift: 0, off: 0, sick: 0 };
      Object.keys(dr.days).forEach(function(k) { if (cnt[dr.days[k].kind] != null) cnt[dr.days[k].kind]++; });
      var legend = types.map(function(t) {
        return '<span><b>' + escapeHtml(t.code) + '</b> ' + escapeHtml(t.name) + ' ' + escapeHtml(t.start) + '&ndash;' + escapeHtml(t.end) + (t.break_start ? ', istirahat ' + escapeHtml(t.break_start) + '&ndash;' + escapeHtml(t.break_end) : '') + '</span>';
      }).join('');
      var rows = attMonthDays(a.month).map(function(date) {
        var v = dr.days[date] || { kind: '', code: '', note: '' };
        var val = v.kind === 'shift' ? 'S:' + v.code : v.kind;
        var cls = v.kind === 'off' ? ' off' : (v.kind === 'sick' ? ' sick' : (v.kind === 'shift' ? ' on' : ''));
        if (!owner) {
          var label = v.kind === 'shift' ? '<b>' + escapeHtml(v.code) + '</b> ' + escapeHtml((v.r && v.r.start_time) || '') + '&ndash;' + escapeHtml((v.r && v.r.end_time) || '') : (v.kind === 'off' ? 'Libur' : (v.kind === 'sick' ? 'Sakit' : '<span class="muted">&ndash;</span>'));
          return '<div class="att-ro' + cls + (date === today ? ' today' : '') + '"><div class="att-ro-date">' + attDayLabel(date) + '</div><div class="att-ro-val">' + label + (v.kind === 'sick' && v.note ? '<div class="muted">' + escapeHtml(v.note) + '</div>' : '') + '</div></div>';
        }
        var opts = '<option value=""' + (val === '' ? ' selected' : '') + '>&ndash; belum diatur</option>' +
          types.map(function(t) { return '<option value="S:' + escapeHtml(t.code) + '"' + (val === 'S:' + t.code ? ' selected' : '') + '>' + escapeHtml(t.code) + ' ' + escapeHtml(t.start) + '–' + escapeHtml(t.end) + '</option>'; }).join('') +
          (v.kind === 'shift' && !types.some(function(t) { return t.code === v.code; }) ? '<option value="S:' + escapeHtml(v.code) + '" selected>' + escapeHtml(v.code) + ' (dihapus dari aturan)</option>' : '') +
          '<option value="off"' + (val === 'off' ? ' selected' : '') + '>Libur</option>' +
          '<option value="sick"' + (val === 'sick' ? ' selected' : '') + '>Sakit (izin)</option>';
        return '<div class="att-ro' + cls + (date === today ? ' today' : '') + '"><div class="att-ro-date">' + attDayLabel(date) + '</div>' +
          '<div class="att-ro-val"><select class="form-control" onchange="onAttRosterCell(\'' + date + '\', this.value)">' + opts + '</select>' +
          (v.kind === 'sick' ? '<input type="text" class="form-control" maxlength="200" placeholder="Catatan sakit (wajib)" value="' + escapeHtml(v.note) + '" oninput="onAttRosterNote(\'' + date + '\', this.value)">' : '') +
          '</div></div>';
      }).join('');
      var quota = Number(cfg.leave_quota || 0);
      return '<div class="card">' +
          picker +
          '<p style="font-size:0.8rem;color:var(--text-muted);margin:0 0 10px;">' + (owner ? 'Tentukan shift, libur, atau sakit (izin yang disetujui Owner) untuk setiap tanggal. Hari yang belum diatur tidak dihitung absensi dan tidak mendapat uang harian.' : 'Jadwal bulanan dari Owner.') + '</p>' +
          '<div class="att-legend">' + legend + '</div>' +
          '<div class="att-chips" style="margin:10px 0;"><span>Shift <b>' + cnt.shift + '</b></span><span class="' + (cnt.off > quota ? 'bad' : '') + '">Libur <b>' + cnt.off + '/' + quota + '</b></span><span>Sakit <b>' + cnt.sick + '</b></span></div>' +
          (owner ? '<div style="display:flex;gap:8px;flex-wrap:wrap;margin-bottom:12px;">' +
            '<button type="button" class="btn btn-secondary" onclick="fillAttRosterFromWeekly()"><i data-lucide="wand-2" style="width:16px;height:16px;"></i> Isi dari jadwal kerja mingguan</button>' +
          '</div>' : '') +
          '<div class="att-roster">' + rows + '</div>' +
          (owner ? '<div class="att-save"><button type="button" class="btn btn-primary" id="attSaveRoster" onclick="saveAttRoster()"' + (dr.dirty ? '' : ' disabled') + '>Simpan Jadwal Bulanan</button></div>' : '') +
        '</div>';
    }

    function attMarkDirty() {
      var dr = attState().draft;
      dr.dirty = JSON.stringify(attDraftPlain(dr.days)) !== JSON.stringify(attDraftPlain(JSON.parse(dr.orig)));
      var btn = document.getElementById('attSaveRoster');
      if (btn) btn.disabled = !dr.dirty;
    }
    function attDraftPlain(days) {
      var o = {};
      Object.keys(days).sort().forEach(function(k) { var v = days[k]; if (v.kind) o[k] = [v.kind, v.kind === 'shift' ? v.code : '', v.kind === 'sick' ? (v.note || '') : '']; });
      return o;
    }
    function onAttRosterCell(date, val) {
      var dr = attState().draft, old = dr.days[date] || {};
      if (!val) delete dr.days[date];
      else if (val.indexOf('S:') === 0) dr.days[date] = { kind: 'shift', code: val.slice(2), note: '' };
      else dr.days[date] = { kind: val, code: '', note: val === 'sick' ? (old.kind === 'sick' ? old.note : '') : '' };
      attMarkDirty();
      var y = window.scrollY;
      attPaint(attRosterHtml());
      window.scrollTo(0, y);
    }
    function onAttRosterNote(date, v) {
      var dr = attState().draft;
      if (dr.days[date]) dr.days[date].note = v;
      attMarkDirty();
    }

    function fillAttRosterFromWeekly() {
      var a = attState(), bid = attRosterBarber(), dr = attDraftFor(bid);
      var types = ((a.roster && a.roster.settings) || {}).shift_types || [];
      if (!types.length) return showToast('warning', 'Belum ada jenis shift di Aturan.');
      var sched = (APP_STATE.data.barberSchedules || []).filter(function(s) { return s.barber_id === bid; });
      var offs = (APP_STATE.data.barberTimeOff || []).filter(function(t) { return t.barber_id === bid; });
      var filled = 0;
      attMonthDays(a.month).forEach(function(date) {
        if (dr.days[date]) return; // tanggal yang sudah diatur tidak ditimpa
        var s = sched.find(function(x) { return Number(x.weekday) === attWd(date); });
        var working = s ? s.is_working : true;
        var dayOff = offs.some(function(t) { return String(t.off_date).slice(0, 10) === date && (!t.start_time || !t.end_time); });
        if (!working || dayOff) { dr.days[date] = { kind: 'off', code: '', note: '' }; filled++; return; }
        var st = s ? s.start_time : '';
        var t = types.find(function(x) { return x.start === st; }) || types[0];
        dr.days[date] = { kind: 'shift', code: t.code, note: '' }; filled++;
      });
      attMarkDirty();
      attPaint(attRosterHtml());
      showToast(filled ? 'success' : 'info', filled ? filled + ' tanggal terisi. Periksa lalu Simpan.' : 'Semua tanggal sudah diatur.');
    }

    function saveAttRoster() {
      var a = attState(), dr = a.draft;
      if (!dr || !dr.dirty) return;
      var orig = attDraftPlain(JSON.parse(dr.orig)), now = attDraftPlain(dr.days), days = [];
      Object.keys(Object.assign({}, orig, now)).forEach(function(k) {
        if (JSON.stringify(orig[k]) === JSON.stringify(now[k])) return;
        var v = dr.days[k];
        if (v && v.kind === 'sick' && !String(v.note || '').trim()) { days.push({ bad: k }); return; }
        days.push(v ? { date: k, kind: v.kind, shift_code: v.code || '', note: v.note || '' } : { date: k, kind: '' });
      });
      var bad = days.filter(function(x) { return x.bad; });
      if (bad.length) return showToast('warning', 'Catatan sakit wajib diisi (' + attDayLabel(bad[0].bad) + ').');
      showLoading('Menyimpan jadwal...');
      google.script.run
        .withSuccessHandler(function(r) {
          hideLoading(); showToast('success', r.message);
          a.draft = null; APP_STATE.payrollCache = null;
          loadAttRoster();
        })
        .withFailureHandler(handleServerError)
        .saveBarberRoster(APP_STATE.authToken, { barber_id: dr.bid, days: days });
    }

    /* ---------- Aturan (Owner) ---------- */
    function drawAttRules() {
      attPaint('<div class="card" style="text-align:center;color:var(--text-muted);padding:32px;">Memuat aturan...</div>');
      google.script.run
        .withSuccessHandler(function(res) {
          if (attState().tab !== 'rules') return;
          attState().rulesTypes = (res.settings.shift_types || []).map(function(t) { return Object.assign({}, t); });
          attState().rules = res.settings;
          attPaint(attRulesHtml());
        })
        .withFailureHandler(function(err) { attPaint(attErrBox(err)); })
        .rosterMonth(APP_STATE.authToken, attState().month);
    }

    function attRulesHtml() {
      var a = attState(), s = a.rules || {}, types = a.rulesTypes || [];
      var num = function(id, label, val, hint) {
        return '<div class="form-group"><label class="form-label" for="' + id + '">' + label + '</label><input type="number" min="0" step="1" id="' + id + '" class="form-control" value="' + escapeHtml(val) + '">' + (hint ? '<div class="att-hint">' + hint + '</div>' : '') + '</div>';
      };
      var typeRows = types.map(function(t, i) {
        var f = function(k, type, ph, extra) { return '<input type="' + type + '" class="form-control" data-k="' + k + '" data-i="' + i + '" value="' + escapeHtml(t[k] == null ? '' : t[k]) + '" placeholder="' + (ph || '') + '" oninput="onAttTypeInput(this)"' + (extra || '') + '>'; };
        return '<div class="att-type">' +
          '<div class="att-type-head"><b>Shift ' + (i + 1) + '</b>' + (types.length > 1 ? '<button type="button" class="btn btn-secondary btn-sm" onclick="removeAttType(' + i + ')">Hapus</button>' : '') + '</div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Kode</label>' + f('code', 'text', 'S1', ' maxlength="6" style="text-transform:uppercase;"') + '</div>' +
            '<div class="form-group"><label class="form-label">Nama</label>' + f('name', 'text', 'Shift 1', ' maxlength="30"') + '</div>' +
            '<div class="form-group"><label class="form-label">Jam masuk</label>' + f('start', 'time') + '</div>' +
            '<div class="form-group"><label class="form-label">Jam pulang</label>' + f('end', 'time') + '</div>' +
            '<div class="form-group"><label class="form-label">Istirahat mulai (boleh kosong)</label>' + f('break_start', 'time') + '</div>' +
            '<div class="form-group"><label class="form-label">Istirahat selesai</label>' + f('break_end', 'time') + '</div>' +
            '<div class="form-group"><label class="form-label">Lama istirahat (menit)</label>' + f('break_minutes', 'number', '0', ' min="0" step="5"') + '</div>' +
          '</div></div>';
      }).join('');
      return '<div class="card" style="margin-bottom:16px;">' +
          '<label class="att-switch"><input type="checkbox" id="attEnabled"' + (s.enabled ? ' checked' : '') + '> <span><b>Nyalakan absensi & uang harian</b><br><small>Jika mati, rekap tetap bisa dilihat tetapi uang harian tidak masuk gaji.</small></span></label>' +
        '</div>' +
        '<div class="card" style="margin-bottom:16px;"><h3 style="font-size:1.05rem;font-weight:800;margin-bottom:4px;">Jenis Shift</h3>' +
          '<p style="font-size:0.8rem;color:var(--text-muted);margin:0 0 12px;">Istirahat hanya dicatat di jadwal, barber tidak perlu absen keluar-masuk saat istirahat. Mengubah jam di sini berlaku untuk jadwal yang disimpan berikutnya; jadwal yang sudah tersimpan tetap memakai jam lamanya.</p>' +
          typeRows +
          (types.length < 6 ? '<button type="button" class="btn btn-secondary" onclick="addAttType()"><i data-lucide="plus" style="width:16px;height:16px;"></i> Tambah jenis shift</button>' : '') +
        '</div>' +
        '<div class="card" style="margin-bottom:16px;"><h3 style="font-size:1.05rem;font-weight:800;margin-bottom:12px;">Uang Harian & Batas</h3>' +
          '<div class="grid-2">' +
            num('attAllow', 'Uang harian per hari (Rp)', s.daily_allowance, 'Untuk tepat waktu & telat ringan yang ditoleransi. Berlaku untuk staf yang Gaji Hariannya tidak diisi di Data Barber.') +
            num('attQuota', 'Jatah libur per bulan (hari)', s.leave_quota, 'Sakit tidak dihitung libur.') +
            num('attLight', 'Telat ringan sampai (menit)', s.light_max, 'Telat 1 sampai angka ini = telat ringan.') +
            num('attLate', 'Telat sampai (menit)', s.late_max, 'Lebih dari angka ini = tidak hadir.') +
            num('attTol', 'Telat ringan yang ditoleransi per bulan (kali)', s.light_tolerance, 'Telat ringan berikutnya dihitung seperti telat.') +
            num('attLimit', 'Batas tidak tepat waktu per bulan (kali)', s.offtime_limit, 'Lebih dari ini = peringatan merah.') +
          '</div>' +
          '<button type="button" class="btn btn-primary" onclick="saveAttRules()">Simpan Aturan</button>' +
        '</div>';
    }
    function onAttTypeInput(el) {
      var t = attState().rulesTypes[Number(el.getAttribute('data-i'))];
      if (t) t[el.getAttribute('data-k')] = el.value;
    }
    function addAttType() {
      var a = attState(), n = a.rulesTypes.length + 1;
      a.rulesTypes.push({ code: 'S' + n, name: 'Shift ' + n, start: '10:00', end: '21:00', break_start: '', break_end: '', break_minutes: 0 });
      attPaint(attRulesHtml());
    }
    function removeAttType(i) { attState().rulesTypes.splice(i, 1); attPaint(attRulesHtml()); }
    function saveAttRules() {
      var a = attState();
      var v = function(id) { return document.getElementById(id).value; };
      var payload = {
        enabled: document.getElementById('attEnabled').checked,
        shift_types: a.rulesTypes.map(function(t) { return Object.assign({}, t, { code: String(t.code || '').toUpperCase().trim() }); }),
        daily_allowance: v('attAllow'), leave_quota: v('attQuota'), light_max: v('attLight'),
        late_max: v('attLate'), light_tolerance: v('attTol'), offtime_limit: v('attLimit')
      };
      showLoading('Menyimpan aturan...');
      google.script.run
        .withSuccessHandler(function(r) {
          hideLoading(); showToast('success', r.message);
          APP_STATE.payrollCache = null;
          if (APP_STATE.data.settings) {
            APP_STATE.data.settings.att_enabled = payload.enabled ? 'true' : 'false';
            APP_STATE.data.settings.att_daily_allowance = String(payload.daily_allowance);
          }
          a.rules = r.settings; a.rulesTypes = (r.settings.shift_types || []).map(function(t) { return Object.assign({}, t); });
          renderSidebarMenu();
          renderAttendancePage();
        })
        .withFailureHandler(handleServerError)
        .saveAttendanceSettings(APP_STATE.authToken, payload);
    }

    /* =========================================================================
       JADWAL KERJA BARBER (jam kerja mingguan + hari/jam libur)
       ========================================================================= */
    var SCH_DAY_NAMES = ['Minggu', 'Senin', 'Selasa', 'Rabu', 'Kamis', 'Jumat', 'Sabtu'];
    var SCH_DAY_ORDER = [1, 2, 3, 4, 5, 6, 0];

    function getScheduleBarberId() {
      var u = APP_STATE.currentUser;
      var d = APP_STATE.data;
      var mine = d.barbers.find(function(b) { return b.user_id === u.id; });
      var canPick = u.role === 'owner' || u.role === 'manager';
      if (!canPick) return mine ? mine.id : '';
      var eligible = d.barbers.filter(function(b) { return (b.staff_role || 'barber') !== 'cashier'; });
      var valid = eligible.some(function(b) { return b.id === APP_STATE.scheduleBarberId; });
      if (!valid) {
        var mineOk = mine && eligible.some(function(b) { return b.id === mine.id; });
        APP_STATE.scheduleBarberId = mineOk ? mine.id : (eligible[0] ? eligible[0].id : '');
      }
      return APP_STATE.scheduleBarberId;
    }

    function onScheduleBarberChange(sel) {
      APP_STATE.scheduleBarberId = sel.value;
      renderSchedulePage();
    }

    function toggleTimeOffAllDay() {
      var all = document.getElementById('toAllDay').checked;
      document.getElementById('toTimes').style.display = all ? 'none' : 'flex';
    }

    function renderSchedulePage() {
      var d = APP_STATE.data;
      var u = APP_STATE.currentUser;
      var bid = getScheduleBarberId();
      var container = document.getElementById('mainContent');

      if (!bid) {
        container.innerHTML = '<div class="card" style="text-align:center;padding:28px;color:var(--text-muted);">Akun Anda belum ditautkan ke data barber. Hubungi owner agar akun ini dihubungkan di menu Data Barber.</div>';
        return;
      }

      var settings = d.settings || {};
      var shopOpen = settings.booking_open_time || '09:00';
      var shopClose = settings.booking_close_time || '21:00';
      var autoOpen = settings.booking_auto_open === 'true';
      var barber = d.barbers.find(function(b) { return b.id === bid; });
      var canPick = u.role === 'owner' || u.role === 'manager';
      var canEdit = u.role === 'owner'; // hanya Owner yang dapat mengubah jadwal kerja
      // slot booking: Owner untuk semua barber; barber & manajer untuk dirinya sendiri
      var myBarber = d.barbers.find(function(b) { return b.user_id === u.id; });
      var canEditSlots = hasModule('booking_slots') && (canEdit || !!(myBarber && myBarber.id === bid));
      var dis = canEdit ? '' : ' disabled';

      var pickerHtml = '';
      if (canPick) {
        pickerHtml = '<div class="form-group" style="max-width:320px;"><label class="form-label">' + (u.role === 'owner' ? 'Atur jadwal untuk' : 'Lihat jadwal') + '</label><select class="form-control" onchange="onScheduleBarberChange(this)">' +
          d.barbers.filter(function(b) { return (b.staff_role || 'barber') !== 'cashier'; }).map(function(b) {
            return '<option value="' + b.id + '"' + (b.id === bid ? ' selected' : '') + '>' + escapeHtml(b.name) + '</option>';
          }).join('') + '</select></div>';
      }

      var sched = (d.barberSchedules || []).filter(function(s) { return s.barber_id === bid; });
      var bkCustomW = (d.barberBookingSchedules || []).some(function(x) { return x.barber_id === bid; });
      var branchList = getActiveBranches();
      var canSetBranch = u.role === 'owner' && branchList.length > 0;
      var needBranch = branchList.length > 1;
      var homeBranch = barber && barber.branch_id ? getBranchName(barber.branch_id) : 'Semua cabang';
      var dayRows = SCH_DAY_ORDER.map(function(wd) {
        var s = sched.find(function(x) { return Number(x.weekday) === wd; });
        var working = s ? s.is_working : true;
        var st = s ? s.start_time : shopOpen;
        var en = s ? s.end_time : shopClose;
        return '<div class="sch-day">' +
          '<label class="sch-name">' +
            '<input type="checkbox" id="schWork' + wd + '"' + (working ? ' checked' : '') + dis + '> ' + SCH_DAY_NAMES[wd] +
          '</label>' +
          '<div class="sch-time">' +
            '<input type="time" id="schStart' + wd + '" class="form-control" value="' + st + '"' + dis + '>' +
            '<span>-</span>' +
            '<input type="time" id="schEnd' + wd + '" class="form-control" value="' + en + '"' + dis + '>' +
          '</div>' +
          // kuota booking kini diatur di tab Booking; nilai lama dipertahankan agar tidak terhapus saat simpan
          '<input type="hidden" id="schMax' + wd + '" value="' + (s && s.max_bookings != null ? s.max_bookings : '') + '">' +
          (canSetBranch
            ? '<label class="sch-branch"><i data-lucide="map-pin" style="width:14px;height:14px;flex-shrink:0;"></i><select id="schBranch' + wd + '" class="form-control">' +
                (function() {
                  var cur = (s && s.branch_id) || (needBranch && barber && barber.branch_id) || '';
                  if (cur && !branchList.some(function(br) { return br.id === cur; })) cur = '';
                  return '<option value="">' + escapeHtml(needBranch ? '— Pilih cabang —' : 'Cabang utama (' + homeBranch + ')') + '</option>' +
                    branchList.map(function(br) { return '<option value="' + br.id + '"' + (cur === br.id ? ' selected' : '') + '>' + escapeHtml(br.name) + '</option>'; }).join('');
                })() +
              '</select></label>'
            : (branchList.length ? '<span class="sch-branch sch-branch-ro"><i data-lucide="map-pin" style="width:14px;height:14px;flex-shrink:0;"></i>' + escapeHtml(s && s.branch_id ? getBranchName(s.branch_id) : homeBranch) + '</span>' : '')) +
        '</div>';
      }).join('');

      var offList = (d.barberTimeOff || []).filter(function(t) {
        return t.barber_id === bid && String(t.off_date) >= d.serverDate;
      });
      var offRows = offList.map(function(t) {
        var range = (t.start_time && t.end_time) ? (t.start_time + ' - ' + t.end_time) : 'Seharian';
        return '<div style="display:flex;justify-content:space-between;align-items:center;gap:10px;padding:10px 0;border-bottom:1px solid var(--border);">' +
          '<div><strong>' + escapeHtml(t.off_date) + '</strong> <span class="badge badge-amber">' + escapeHtml(range) + '</span>' +
            (t.reason ? '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:2px;">' + escapeHtml(t.reason) + '</div>' : '') + '</div>' +
          (canEdit ? '<button type="button" class="btn btn-secondary btn-sm" onclick="deleteTimeOff(\'' + t.id + '\')">Hapus</button>' : '') +
        '</div>';
      }).join('');

      var slotDays = (d.barberSlotDays || []).filter(function(x) { return x.barber_id === bid && String(x.slot_date) >= d.serverDate; });
      var slotRows = slotDays.map(function(x) {
        var day = String(x.slot_date).slice(0, 10);
        var used = d.appointments.filter(function(a) {
          return a.barber_id === bid && String(a.appointment_date).slice(0, 10) === day && a.type === 'booking' && a.status !== 'cancelled' && a.status !== 'skipped';
        }).length;
        var q = (x.max_bookings != null && x.max_bookings !== '') ? Number(x.max_bookings) : null;
        var full = q !== null && used >= q;
        return '<div style="display:flex;justify-content:space-between;align-items:center;gap:10px;padding:10px 0;border-bottom:1px solid var(--border);">' +
          '<div><strong>' + escapeHtml(day) + '</strong> <span class="badge badge-amber">' + escapeHtml(x.start_time + ' - ' + x.end_time) + '</span> ' +
            '<span class="badge ' + (full ? 'badge-red' : 'badge-green') + '">' + (q === null ? used + ' booking' : used + '/' + q + ' slot' + (full ? ' - PENUH' : '')) + '</span>' +
            (x.note ? '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:2px;">' + escapeHtml(x.note) + '</div>' : '') + '</div>' +
          (canEditSlots ? '<button type="button" class="btn btn-secondary btn-sm" onclick="deleteSlotDay(' + String.fromCharCode(39) + day + String.fromCharCode(39) + ')">Hapus</button>' : '') +
        '</div>';
      }).join('');

      var slotEmpty = '<div style="color:var(--text-muted);font-size:0.85rem;padding:6px 0;">' + (bkCustomW
        ? 'Tidak ada slot tanggal khusus. Booking online mengikuti Jadwal Booking Mingguan.'
        : autoOpen
        ? 'Tidak ada slot tanggal khusus. Booking online tetap terbuka otomatis setiap hari kerja sesuai jadwal mingguan.'
        : 'Belum ada slot booking untuk tanggal mendatang. Pelanggan tidak bisa booking online sampai slot dibuka.') + '</div>';
      // Owner: buka booking online otomatis mengikuti jadwal kerja mingguan (pengaturan toko)
      var autoHtml = (u.role === 'owner' && hasModule('booking_slots')) ?
        '<label class="auto-open-row" style="display:flex;gap:10px;align-items:flex-start;padding:12px;margin:8px 0 0;border:1px solid var(--border);border-radius:10px;cursor:pointer;">' +
          '<input type="checkbox" id="bookingAutoOpen" style="margin-top:3px;"' + (autoOpen ? ' checked' : '') + ' onchange="toggleBookingAutoOpen(this)">' +
          '<span><strong>Buka booking online otomatis sesuai jadwal kerja</strong>' +
          '<span style="display:block;font-size:0.8rem;color:var(--text-muted);margin-top:2px;">Berlaku untuk barber yang belum punya Jadwal Booking Mingguan. Pelanggan bisa booking setiap hari kerja barber, pada jam di Jadwal Kerja Mingguan, sampai 30 hari ke depan. Hari libur mingguan dan tanggal di Libur / Tidak Tersedia tetap tertutup. Slot tanggal khusus di bawah tetap bisa dipakai untuk mengubah jam atau kuota hari tertentu.</span></span>' +
        '</label>' : '';
      var slotFormHtml = canEditSlots ?
          '<p style="font-size:0.8rem;color:var(--text-muted);margin:4px 0 12px;">' + ((autoOpen || bkCustomW)
            ? 'Booking online sudah terbuka sesuai jadwal mingguan. Buka slot tanggal tertentu di sini hanya bila jam atau kuota hari itu berbeda, misalnya besok hanya 2 slot antara jam 13:00 - 17:00.'
            : 'Pelanggan hanya bisa booking online pada tanggal yang dibuka di sini. Tanpa slot booking, nama barber tetap tampil di halaman booking tetapi tidak bisa dipilih. Contoh: besok buka 2 slot antara jam 13:00 - 17:00; setelah 2 booking masuk, tanggal itu otomatis penuh.') + '</p>' +
          '<div class="sch-form">' +
          '<div class="form-group"><label class="form-label">Tanggal</label><input type="date" id="sdDate" class="form-control" min="' + d.serverDate + '" value="' + d.serverDate + '"></div>' +
          '<div class="form-group"><label class="form-label">Jam buka - jam tutup slot</label>' +
            '<div style="display:flex;gap:8px;align-items:center;"><input type="time" id="sdStart" class="form-control" style="width:130px;" value="13:00"><span>-</span><input type="time" id="sdEnd" class="form-control" style="width:130px;" value="17:00"></div></div>' +
          '<div class="form-group"><label class="form-label">Jumlah slot booking</label><input type="number" min="1" max="100" id="sdMax" class="form-control" style="max-width:140px;" placeholder="Bebas" value="2"></div>' +
          '<div class="form-group"><label class="form-label">Catatan (opsional)</label><input type="text" id="sdNote" class="form-control" maxlength="120" placeholder="Contoh: hanya menerima 2 pelanggan"></div>' +
          '<button type="button" class="btn btn-primary" onclick="saveSlotDay()">Simpan Slot Booking</button>' +
          '</div>' : '';

      // Jadwal booking mingguan: terpisah dari jadwal kerja (hari, jam, dan kuota booking online)
      var bkSched = (d.barberBookingSchedules || []).filter(function(x) { return x.barber_id === bid; });
      var bkCustom = bkSched.length > 0;
      var bkDis = canEditSlots ? '' : ' disabled';
      var bkRows = SCH_DAY_ORDER.map(function(wd) {
        var k = bkSched.find(function(x) { return Number(x.weekday) === wd; });
        var w = sched.find(function(x) { return Number(x.weekday) === wd; });
        // belum diatur: isian awal disalin dari jadwal kerja agar mudah diubah
        var open = bkCustom ? !!(k && k.is_open) : (w ? !!w.is_working : true);
        var st = k ? k.start_time : (w ? w.start_time : shopOpen);
        var en = k ? k.end_time : (w ? w.end_time : shopClose);
        var mx = k ? k.max_bookings : (w ? w.max_bookings : null);
        return '<div class="sch-day">' +
          '<label class="sch-name"><input type="checkbox" id="bkOpen' + wd + '"' + (open ? ' checked' : '') + bkDis + '> ' + SCH_DAY_NAMES[wd] + '</label>' +
          '<div class="sch-time">' +
            '<input type="time" id="bkStart' + wd + '" class="form-control" value="' + escapeHtml(st || '') + '"' + bkDis + '>' +
            '<span>-</span>' +
            '<input type="time" id="bkEnd' + wd + '" class="form-control" value="' + escapeHtml(en || '') + '"' + bkDis + '>' +
          '</div>' +
          '<label class="sch-quota">Kuota/hari ' +
            '<input type="number" min="1" max="100" id="bkMax' + wd + '" class="form-control" placeholder="Bebas" value="' + (mx != null && mx !== '' ? escapeHtml(mx) : '') + '"' + bkDis + '></label>' +
        '</div>';
      }).join('');
      var bkStatus = bkCustom
        ? '<div class="bk-sched-state on"><i data-lucide="calendar-check"></i>Aktif: booking online mengikuti jadwal booking ini, bukan jadwal kerja.</div>'
        : '<div class="bk-sched-state"><i data-lucide="info"></i>Belum diatur. Saat ini booking online ' + (autoOpen ? 'mengikuti jadwal kerja.' : 'hanya pada slot tanggal khusus.') + ' Isian di bawah disalin dari jadwal kerja; ubah lalu simpan untuk memakai jadwal booking sendiri.</div>';
      var bookingSchedHtml = hasModule('booking_slots') ?
        '<div class="card" style="margin-bottom:16px;">' +
          '<h3 style="font-size:1.05rem;font-weight:800;">Jadwal Booking Mingguan' + (barber && !canPick ? ' - ' + escapeHtml(barber.name) : '') + '</h3>' +
          '<p style="font-size:0.8rem;color:var(--text-muted);margin:4px 0 10px;">Hari dan jam pelanggan bisa booking online, terpisah dari jadwal kerja. Boleh berbeda dari jam kerja, misalnya kerja 10:00-21:00 tetapi booking hanya 13:00-18:00. Kuota/hari kosong = tidak dibatasi. Slot tanggal khusus dan Libur / Tidak Tersedia tetap berlaku.</p>' +
          bkStatus + bkRows +
          (canEditSlots ? '<div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:14px;">' +
            '<button type="button" class="btn btn-primary" onclick="saveBookingScheduleForm()">Simpan Jadwal Booking</button>' +
            (bkCustom ? '<button type="button" class="btn btn-secondary" onclick="clearBookingSchedule()">Hapus Jadwal Booking</button>' : '') +
          '</div>' : '') +
        '</div>' : '';

      // Tata letak bertab: Jadwal Kerja | Booking | Libur (pilihan barber berlaku untuk semua tab)
      var emptyLine = function(t) { return '<div style="color:var(--text-muted);font-size:0.85rem;padding:6px 0;">' + t + '</div>'; };
      var hasSlots = hasModule('booking_slots');
      var tab = APP_STATE.scheduleTab || 'work';
      if (tab === 'booking' && !hasSlots) tab = 'work';
      var bookingOn = bkCustom || autoOpen || slotDays.length > 0;
      var tabBtn = function(id, label, extra) {
        return '<button type="button" class="' + (tab === id ? 'on' : '') + '" aria-pressed="' + (tab === id) + '" onclick="setScheduleTab(\'' + id + '\')">' + label + (extra || '') + '</button>';
      };
      var head =
        (canPick ? '<div class="sch-top">' + pickerHtml + '</div>' : '') +
        '<div class="pr-tabs sch-tabs" role="group" aria-label="Bagian jadwal">' +
          tabBtn('work', 'Jadwal Kerja') +
          (hasSlots ? tabBtn('booking', 'Booking', '<span class="sch-dot' + (bookingOn ? ' on' : '') + '" title="' + (bookingOn ? 'Booking online terbuka' : 'Booking online belum dibuka') + '"></span>') : '') +
          tabBtn('off', 'Libur', offList.length ? '<span class="sch-count">' + offList.length + '</span>' : '') +
        '</div>';

      var body = '';
      if (tab === 'work') {
        if (canEdit) {
          body =
            '<div class="card">' +
              '<h3 style="font-size:1.05rem;font-weight:800;">Jadwal Kerja Mingguan' + (barber && !canPick ? ' - ' + escapeHtml(barber.name) : '') + '</h3>' +
              '<p style="font-size:0.8rem;color:var(--text-muted);margin:4px 0 12px;">Jam kerja untuk shift dan POS. ' +
                (hasSlots ? (bkCustom ? 'Booking online barber ini diatur di tab Booking.' : (autoOpen ? 'Selama Jadwal Booking belum diatur, booking online mengikuti hari dan jam di sini.' : 'Booking online diatur di tab Booking.')) : '') +
                ' Jam buka toko: ' + escapeHtml(shopOpen) + ' - ' + escapeHtml(shopClose) + '.' +
                (branchList.length ? ' Cabang tiap hari menentukan lokasi shift, transaksi POS, dan booking pelanggan pada hari itu' + (canSetBranch && needBranch ? '; setiap hari kerja wajib diisi cabangnya.' : '.') : '') + '</p>' +
              dayRows +
              '<div style="margin-top:14px;"><button type="button" class="btn btn-primary" onclick="saveScheduleForm()">Simpan Jadwal Kerja</button></div>' +
            '</div>';
        } else {
          // tampilan hanya-lihat (barber & manajer): ringkasan jadwal, bukan formulir
          var todayWd = new Date(String(d.serverDate).slice(0, 10) + 'T00:00:00Z').getUTCDay();
          var workDays = 0;
          var viewRows = SCH_DAY_ORDER.map(function(wd) {
            var s = sched.find(function(x) { return Number(x.weekday) === wd; });
            var working = s ? s.is_working : true;
            if (working) workDays++;
            var st = s ? s.start_time : shopOpen, en = s ? s.end_time : shopClose;
            var br = (s && s.branch_id) || (barber && barber.branch_id) || '';
            var meta = [];
            if (working && branchList.length) meta.push('<span><i data-lucide="map-pin"></i>' + escapeHtml(br ? getBranchName(br) : 'Semua cabang') + '</span>');
            return '<div class="schv-row' + (working ? '' : ' off') + (wd === todayWd ? ' today' : '') + '">' +
              '<div class="schv-day">' + SCH_DAY_NAMES[wd] + (wd === todayWd ? '<span class="schv-today">Hari ini</span>' : '') + '</div>' +
              '<div class="schv-main">' +
                (working ? '<div class="schv-time">' + escapeHtml(st) + ' &ndash; ' + escapeHtml(en) + '</div>' : '<span class="badge badge-gray">Libur</span>') +
                (meta.length ? '<div class="schv-meta">' + meta.join('') + '</div>' : '') +
              '</div>' +
            '</div>';
          }).join('');
          body =
            '<div class="card">' +
              '<div class="schv-head">' +
                '<div><h3 style="font-size:1.05rem;font-weight:800;">Jadwal Kerja Mingguan' + (barber && !canPick ? ' &ndash; ' + escapeHtml(barber.name) : '') + '</h3>' +
                '<div style="font-size:0.8rem;color:var(--text-muted);margin-top:2px;">' + workDays + ' hari kerja per minggu</div></div>' +
                '<span class="schv-lock"><i data-lucide="lock"></i> Diatur oleh Owner</span>' +
              '</div>' +
              '<div class="schv-list">' + viewRows + '</div>' +
              '<p style="font-size:0.78rem;color:var(--text-muted);margin:12px 0 0;">Perlu ganti jadwal kerja, cabang, atau izin libur? Hubungi Owner.</p>' +
            '</div>';
        }
      } else if (tab === 'booking') {
        body = bookingSchedHtml +
          '<div class="card" style="margin-bottom:16px;">' +
            '<h3 style="font-size:1.05rem;font-weight:800;">Slot Tanggal Khusus</h3>' +
            (canEditSlots ? slotFormHtml : '<p style="font-size:0.8rem;color:var(--text-muted);margin:4px 0 0;">Tanggal dengan jam atau kuota booking berbeda dari jadwal mingguan.</p>') +
            '<div style="margin-top:' + (canEditSlots ? '16' : '8') + 'px;">' + (slotRows || slotEmpty) + '</div>' +
          '</div>' +
          (autoHtml ? '<div class="card"><h3 style="font-size:1.05rem;font-weight:800;">Barber Tanpa Jadwal Booking</h3>' + autoHtml + '</div>' : '');
      } else {
        body =
          '<div class="card">' +
            '<h3 style="font-size:1.05rem;font-weight:800;">Libur / Tidak Tersedia</h3>' +
            (canEdit ?
            '<p style="font-size:0.8rem;color:var(--text-muted);margin:4px 0 12px;">Tutup tanggal atau jam tertentu (izin, sakit, keperluan lain). Berlaku untuk shift dan booking.</p>' +
            '<div class="form-group"><label class="form-label">Tanggal</label><input type="date" id="toDate" class="form-control" min="' + d.serverDate + '" value="' + d.serverDate + '"></div>' +
            '<label style="display:flex;align-items:center;gap:8px;margin-bottom:10px;cursor:pointer;"><input type="checkbox" id="toAllDay" checked onchange="toggleTimeOffAllDay()"> Libur seharian</label>' +
            '<div id="toTimes" style="display:none;gap:8px;align-items:center;margin-bottom:10px;">' +
              '<input type="time" id="toStart" class="form-control" style="width:130px;" value="12:00"><span>-</span>' +
              '<input type="time" id="toEnd" class="form-control" style="width:130px;" value="14:00">' +
            '</div>' +
            '<div class="form-group"><label class="form-label">Alasan (opsional)</label><input type="text" id="toReason" class="form-control" maxlength="120" placeholder="Contoh: izin keluarga"></div>' +
            '<button type="button" class="btn btn-primary" onclick="addTimeOff()">Tambah Libur</button>' :
            '<p style="font-size:0.8rem;color:var(--text-muted);margin:4px 0 0;">Izin libur diatur oleh Owner.</p>') +
            '<div style="margin-top:' + (canEdit ? '16' : '8') + 'px;">' + (offRows || emptyLine('Belum ada jadwal libur mendatang.')) + '</div>' +
          '</div>';
      }
      container.innerHTML = head + body;
    }

    function setScheduleTab(t) {
      APP_STATE.scheduleTab = t;
      renderSchedulePage();
      if (typeof lucide !== 'undefined') lucide.createIcons();
      window.scrollTo(0, 0);
    }

    function saveSlotDay() {
      var bid = getScheduleBarberId();
      var date = document.getElementById('sdDate').value;
      if (!date) { showToast('warning', 'Pilih tanggal terlebih dahulu.'); return; }
      var mx = document.getElementById('sdMax').value;
      var payload = {
        barber_id: bid,
        slot_date: date,
        start_time: document.getElementById('sdStart').value,
        end_time: document.getElementById('sdEnd').value,
        max_bookings: mx === '' ? null : Number(mx),
        note: document.getElementById('sdNote').value
      };
      showLoading('Menyimpan slot...');
      google.script.run
        .withSuccessHandler(function(r) { hideLoading(); showToast(r.message.indexOf('Perhatian') !== -1 ? 'warning' : 'success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveBarberSlotDay(APP_STATE.authToken, payload);
    }

    function saveBookingScheduleForm() {
      var days = [];
      for (var wd = 0; wd <= 6; wd++) {
        var mx = document.getElementById('bkMax' + wd).value;
        days.push({
          weekday: wd,
          is_open: document.getElementById('bkOpen' + wd).checked,
          start_time: document.getElementById('bkStart' + wd).value,
          end_time: document.getElementById('bkEnd' + wd).value,
          max_bookings: mx === '' ? null : Number(mx)
        });
      }
      showLoading('Menyimpan jadwal booking...');
      google.script.run
        .withSuccessHandler(function(r) { hideLoading(); showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveBarberBookingSchedule(APP_STATE.authToken, { barber_id: getScheduleBarberId(), days: days });
    }

    function clearBookingSchedule() {
      Swal.fire({
        title: 'Hapus jadwal booking?',
        text: 'Booking online barber ini kembali mengikuti pengaturan sebelumnya (jadwal kerja bila booking otomatis menyala, atau hanya slot tanggal khusus). Booking yang sudah masuk tidak terhapus.',
        icon: 'warning', showCancelButton: true, confirmButtonText: 'Ya, hapus', cancelButtonText: 'Batal'
      }).then(function(res) {
        if (!res.isConfirmed) return;
        showLoading('Menghapus jadwal booking...');
        google.script.run
          .withSuccessHandler(function(r) { hideLoading(); showToast('success', r.message); refreshAllData(false); })
          .withFailureHandler(handleServerError)
          .saveBarberBookingSchedule(APP_STATE.authToken, { barber_id: getScheduleBarberId(), clear: true });
      });
    }

    function toggleBookingAutoOpen(el) {
      var on = !!el.checked;
      showLoading('Menyimpan pengaturan...');
      google.script.run
        .withSuccessHandler(function() {
          hideLoading();
          showToast('success', on ? 'Booking online kini terbuka otomatis sesuai jadwal kerja.' : 'Booking online kembali hanya pada tanggal yang dibuka di Slot Booking.');
          refreshAllData(false);
        })
        .withFailureHandler(function(e) { el.checked = !on; handleServerError(e); })
        .saveShopSettings(APP_STATE.authToken, { booking_auto_open: on ? 'true' : 'false' });
    }

    function deleteSlotDay(date) {
      showLoading('Menghapus...');
      google.script.run
        .withSuccessHandler(function(r) { hideLoading(); showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .deleteBarberSlotDay(APP_STATE.authToken, getScheduleBarberId(), date);
    }

    function saveScheduleForm() {
      var bid = getScheduleBarberId();
      var days = [];
      for (var wd = 0; wd <= 6; wd++) {
        days.push({
          weekday: wd,
          is_working: document.getElementById('schWork' + wd).checked,
          start_time: document.getElementById('schStart' + wd).value,
          end_time: document.getElementById('schEnd' + wd).value,
          max_bookings: document.getElementById('schMax' + wd).value === '' ? null : Number(document.getElementById('schMax' + wd).value)
        });
        var brSel = document.getElementById('schBranch' + wd);
        if (brSel) days[days.length - 1].branch_id = brSel.value;
      }
      if (getActiveBranches().length > 1) {
        var miss = days.filter(function(x) { return x.is_working && x.branch_id === ''; });
        if (miss.length) {
          showToast('warning', 'Pilih cabang tugas untuk hari ' + miss.map(function(x) { return SCH_DAY_NAMES[x.weekday]; }).join(', ') + '.');
          var el = document.getElementById('schBranch' + miss[0].weekday);
          if (el) el.focus();
          return;
        }
      }
      showLoading('Menyimpan jadwal...');
      google.script.run
        .withSuccessHandler(function(r) { hideLoading(); showToast(r.message.indexOf('Perhatian') !== -1 ? 'warning' : 'success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveBarberSchedule(APP_STATE.authToken, { barber_id: bid, days: days });
    }

    function addTimeOff() {
      var bid = getScheduleBarberId();
      var allDay = document.getElementById('toAllDay').checked;
      var date = document.getElementById('toDate').value;
      if (!date) { showToast('warning', 'Pilih tanggal terlebih dahulu.'); return; }
      var payload = {
        barber_id: bid,
        off_date: date,
        start_time: allDay ? '' : document.getElementById('toStart').value,
        end_time: allDay ? '' : document.getElementById('toEnd').value,
        reason: document.getElementById('toReason').value
      };
      showLoading('Menyimpan libur...');
      google.script.run
        .withSuccessHandler(function(r) {
          hideLoading();
          showToast(r.conflicts > 0 ? 'warning' : 'success', r.message);
          refreshAllData(false);
        })
        .withFailureHandler(handleServerError)
        .saveBarberTimeOff(APP_STATE.authToken, payload);
    }

    function deleteTimeOff(id) {
      showLoading('Menghapus...');
      google.script.run
        .withSuccessHandler(function(r) { hideLoading(); showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .deleteBarberTimeOff(APP_STATE.authToken, id);
    }

    /* =========================================================================
       QRIS PER CABANG
       Owner menyimpan kode QRIS toko per cabang. Kasir menampilkan QR saat pembayaran;
       bila diaktifkan, nominal transaksi disisipkan ke QR (tag 54). Konfirmasi manual.
       ========================================================================= */
    var QRIS_LIBS = {
      decode: { url: 'https://cdn.jsdelivr.net/npm/jsqr@1.4.0/dist/jsQR.js', ready: function() { return typeof jsQR === 'function'; } },
      encode: { url: 'https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.js', ready: function() { return typeof qrcode === 'function'; } }
    };
    function loadQrisLib(name) {
      var lib = QRIS_LIBS[name];
      if (lib.ready()) return Promise.resolve();
      if (lib.promise) return lib.promise;
      lib.promise = new Promise(function(resolve, reject) {
        var s = document.createElement('script');
        s.src = lib.url;
        s.onload = function() { lib.ready() ? resolve() : reject(new Error('Library QR gagal dimuat.')); };
        s.onerror = function() { lib.promise = null; reject(new Error('Library QR gagal dimuat. Periksa koneksi internet.')); };
        document.head.appendChild(s);
      });
      return lib.promise;
    }

    function qrisCrc16(str) {
      var crc = 0xFFFF;
      var bytes = unescape(encodeURIComponent(str));
      for (var i = 0; i < bytes.length; i++) {
        crc ^= bytes.charCodeAt(i) << 8;
        for (var j = 0; j < 8; j++) crc = (crc & 0x8000) ? ((crc << 1) ^ 0x1021) & 0xFFFF : (crc << 1) & 0xFFFF;
      }
      return ('0000' + crc.toString(16).toUpperCase()).slice(-4);
    }
    function qrisParse(p) { // TLV tingkat atas: [{id, value}], null bila tidak valid
      var out = [], i = 0;
      while (i < p.length) {
        var id = p.substr(i, 2), len = Number(p.substr(i + 2, 2));
        if (!/^\d\d$/.test(id) || !/^\d\d$/.test(p.substr(i + 2, 2)) || i + 4 + len > p.length) return null;
        out.push({ id: id, value: p.substr(i + 4, len) });
        i += 4 + len;
      }
      return out;
    }
    function qrisValidate(p) { // '' bila valid, selain itu pesan kesalahan
      p = String(p || '').trim();
      if (p.indexOf('000201') !== 0 || p.length < 40) return 'Kode ini bukan QRIS. Pastikan gambar yang diunggah adalah QRIS toko.';
      var tlv = qrisParse(p);
      if (!tlv || !tlv.length || tlv[tlv.length - 1].id !== '63') return 'Format kode QRIS tidak dikenali.';
      if (qrisCrc16(p.slice(0, -4)) !== p.slice(-4).toUpperCase()) return 'Kode QRIS rusak (checksum tidak cocok). Coba gambar yang lebih jelas.';
      return '';
    }
    function qrisField(p, id) {
      var f = (qrisParse(p) || []).find(function(x) { return x.id === id; });
      return f ? f.value : '';
    }
    function qrisWithAmount(p, amount) { // QRIS dinamis: tag 01 = 12, tag 54 = nominal, CRC dihitung ulang
      var amt = String(Math.round(Number(amount) || 0));
      var tlv = (qrisParse(p) || []).filter(function(x) { return x.id !== '54' && x.id !== '63'; });
      if (!tlv.length || amt === '0') return p;
      tlv.forEach(function(x) { if (x.id === '01') x.value = '12'; });
      tlv.push({ id: '54', value: amt });
      tlv.sort(function(a, b) { return Number(a.id) - Number(b.id); });
      var body = tlv.map(function(x) { return x.id + ('0' + x.value.length).slice(-2) + x.value; }).join('') + '6304';
      return body + qrisCrc16(body);
    }
    function qrisSvg(text, px) {
      var qr = qrcode(0, 'M');
      qr.addData(text);
      qr.make();
      var n = qr.getModuleCount(), quiet = 4, size = n + quiet * 2, path = '';
      for (var r = 0; r < n; r++) for (var c = 0; c < n; c++) if (qr.isDark(r, c)) path += 'M' + (c + quiet) + ' ' + (r + quiet) + 'h1v1h-1z';
      return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + size + ' ' + size + '" width="' + px + '" height="' + px + '" shape-rendering="crispEdges" style="display:block;max-width:100%;height:auto;background:#fff;">' +
        '<path d="' + path + '" fill="#000"/></svg>';
    }
    function branchQris(branchId) {
      var b = (APP_STATE.data.branches || []).find(function(x) { return x.id === branchId; });
      return b && b.qris_payload ? b : null;
    }

    /* --- Pengaturan QRIS cabang (Owner) --- */
    function openBranchQrisModal(branchId) {
      var b = (APP_STATE.data.branches || []).find(function(x) { return x.id === branchId; });
      if (!b) return;
      APP_STATE.qrisDraft = { branchId: branchId, payload: b.qris_payload || '', dynamic: b.qris_dynamic !== false };
      renderBranchQrisModal();
    }
    function renderBranchQrisModal(errMsg) {
      var dr = APP_STATE.qrisDraft, b = (APP_STATE.data.branches || []).find(function(x) { return x.id === dr.branchId; });
      var merchant = dr.payload ? qrisField(dr.payload, '59') : '';
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">QRIS ' + escapeHtml(b ? b.name : '') + '</h3>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin-bottom:14px;">Unggah foto/screenshot QRIS cabang ini (dari bank atau penyedia QRIS). QR akan tampil di layar Kasir saat pelanggan membayar dengan QRIS.</p>' +
        '<div id="qrisPreview" style="display:flex;flex-direction:column;align-items:center;gap:6px;margin-bottom:14px;">' +
          (dr.payload ? '<div style="color:var(--text-muted);font-size:0.85rem;">Memuat QR...</div>' : '<div style="width:100%;padding:22px;border:1.5px dashed var(--border);border-radius:12px;text-align:center;color:var(--text-muted);font-size:0.85rem;">Belum ada QRIS untuk cabang ini.</div>') +
        '</div>' +
        (merchant ? '<div style="text-align:center;font-weight:700;margin:-6px 0 14px;">' + escapeHtml(merchant) + '</div>' : '') +
        (errMsg ? '<div style="background:#fdecec;color:#b42318;border-radius:10px;padding:10px 12px;font-size:0.85rem;margin-bottom:12px;">' + escapeHtml(errMsg) + '</div>' : '') +
        '<div class="form-group"><label class="form-label">' + (dr.payload ? 'Ganti gambar QRIS' : 'Gambar QRIS') + '</label>' +
          '<input type="file" accept="image/*" class="form-control" onchange="onQrisImagePicked(this)"></div>' +
        '<label style="display:flex;gap:8px;align-items:flex-start;margin:4px 0 16px;cursor:pointer;font-size:0.88rem;">' +
          '<input type="checkbox" id="qrisDynamic"' + (dr.dynamic ? ' checked' : '') + ' onchange="APP_STATE.qrisDraft.dynamic=this.checked" style="margin-top:3px;">' +
          '<span><b>Nominal otomatis</b><br><span style="color:var(--text-muted);font-size:0.8rem;">Total transaksi langsung terisi saat pelanggan memindai. Matikan bila aplikasi pembayaran pelanggan menolak QR-nya.</span></span></label>' +
        '<div style="display:flex;justify-content:space-between;gap:8px;flex-wrap:wrap;">' +
          ((b && b.qris_payload) ? '<button type="button" class="btn btn-danger" onclick="saveBranchQris(true)">Hapus QRIS</button>' : '<span></span>') +
          '<div style="display:flex;gap:8px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="button" class="btn btn-primary" onclick="saveBranchQris(false)"' + (dr.payload ? '' : ' disabled') + '>Simpan QRIS</button>' +
          '</div>' +
        '</div>'
      );
      if (dr.payload) {
        loadQrisLib('encode').then(function() {
          var box = document.getElementById('qrisPreview');
          if (box) box.innerHTML = qrisSvg(dr.payload, 220);
        }).catch(function(e) { var box = document.getElementById('qrisPreview'); if (box) box.textContent = e.message; });
      }
    }
    function onQrisImagePicked(input) {
      var file = input.files && input.files[0];
      if (!file) return;
      showLoading('Membaca QRIS...');
      loadQrisLib('decode').then(function() {
        return new Promise(function(resolve, reject) {
          var img = new Image();
          img.onload = function() {
            var scale = Math.min(1, 1600 / Math.max(img.width, img.height));
            var cv = document.createElement('canvas');
            cv.width = Math.round(img.width * scale); cv.height = Math.round(img.height * scale);
            var cx = cv.getContext('2d');
            cx.drawImage(img, 0, 0, cv.width, cv.height);
            var data = cx.getImageData(0, 0, cv.width, cv.height);
            var res = jsQR(data.data, cv.width, cv.height, { inversionAttempts: 'attemptBoth' });
            URL.revokeObjectURL(img.src);
            res ? resolve(res.data) : reject(new Error('QR tidak terbaca dari gambar ini. Gunakan foto/screenshot yang lebih jelas dan tidak terpotong.'));
          };
          img.onerror = function() { reject(new Error('File bukan gambar yang dapat dibaca.')); };
          img.src = URL.createObjectURL(file);
        });
      }).then(function(text) {
        hideLoading();
        text = String(text || '').trim();
        var err = qrisValidate(text);
        if (err) { renderBranchQrisModal(err); return; }
        APP_STATE.qrisDraft.payload = text;
        renderBranchQrisModal();
      }).catch(function(e) { hideLoading(); renderBranchQrisModal(e.message); });
    }
    function saveBranchQris(remove) {
      var dr = APP_STATE.qrisDraft;
      if (remove) {
        Swal.fire({ icon: 'warning', title: 'Hapus QRIS cabang ini?', showCancelButton: true, confirmButtonText: 'Hapus', cancelButtonText: 'Batal', confirmButtonColor: '#DC2626' })
          .then(function(r) { if (r.isConfirmed) doSaveBranchQris(dr.branchId, '', true); });
        return;
      }
      doSaveBranchQris(dr.branchId, dr.payload, dr.dynamic);
    }
    function doSaveBranchQris(branchId, payload, dynamic) {
      showLoading('Menyimpan QRIS...');
      google.script.run
        .withSuccessHandler(function(r) { hideLoading(); closeModal(); showToast('success', r.message); refreshAllData(); })
        .withFailureHandler(handleServerError)
        .saveBranchQris(APP_STATE.authToken, branchId, payload, dynamic);
    }

    /* --- Tampilkan QRIS di Kasir --- */
    function showPosQris(branchId, amount, onPaid) {
      var b = branchQris(branchId);
      var payload = b.qris_dynamic !== false ? qrisWithAmount(b.qris_payload, amount) : b.qris_payload;
      var merchant = qrisField(b.qris_payload, '59');
      APP_STATE.qrisOnPaid = onPaid;
      openModal(
        '<div style="text-align:center;">' +
          '<div style="font-size:0.78rem;font-weight:700;letter-spacing:.05em;color:var(--text-muted);text-transform:uppercase;">Bayar dengan QRIS</div>' +
          '<div style="font-size:1.6rem;font-weight:800;color:var(--primary);margin:2px 0 10px;">' + formatRupiah(amount) + '</div>' +
          '<div id="posQrisBox" style="display:flex;justify-content:center;margin-bottom:8px;"><div style="padding:60px 0;color:var(--text-muted);">Memuat QR...</div></div>' +
          '<div style="font-weight:700;">' + escapeHtml(merchant || b.name) + '</div>' +
          '<div style="font-size:0.8rem;color:var(--text-muted);margin-bottom:12px;">' + escapeHtml(b.name) + '</div>' +
          '<div style="background:#FFF7E6;border:1px solid #F3D98F;color:#8A5A12;border-radius:10px;padding:10px 12px;font-size:0.82rem;text-align:left;margin-bottom:14px;">' +
            (b.qris_dynamic !== false
              ? 'Nominal sudah terisi otomatis. Jika aplikasi pelanggan meminta nominal, minta pelanggan mengisi <b>' + formatRupiah(amount) + '</b>.'
              : 'Minta pelanggan mengisi nominal <b>' + formatRupiah(amount) + '</b>.') +
            ' Tekan <b>Pembayaran Diterima</b> setelah dana benar-benar masuk (cek notifikasi/mutasi).' +
          '</div>' +
          '<div style="display:flex;gap:8px;">' +
            '<button type="button" class="btn btn-secondary" style="flex:1;" onclick="closeModal()">Batal</button>' +
            '<button type="button" class="btn btn-primary" style="flex:2;" onclick="confirmPosQrisPaid()"><i data-lucide="check-circle" style="width:18px;height:18px;"></i> Pembayaran Diterima</button>' +
          '</div>' +
        '</div>'
      );
      loadQrisLib('encode').then(function() {
        var box = document.getElementById('posQrisBox');
        if (box) box.innerHTML = qrisSvg(payload, 280);
      }).catch(function(e) { var box = document.getElementById('posQrisBox'); if (box) box.innerHTML = '<div style="padding:30px 0;color:#b42318;">' + escapeHtml(e.message) + '</div>'; });
    }
    function confirmPosQrisPaid() {
      var fn = APP_STATE.qrisOnPaid;
      APP_STATE.qrisOnPaid = null;
      closeModal();
      if (fn) fn();
    }

    function renderBranchesPage() {
      var branches = APP_STATE.data.branches || [];
      var rows = branches.map(function(b) {
        var statusBadge = b.is_active ? '<span class="badge badge-green">Aktif</span>' : '<span class="badge badge-red">Nonaktif</span>';
        return '<tr>' +
          '<td><strong>' + escapeHtml(b.id) + '</strong></td>' +
          '<td>' + escapeHtml(b.name) + '</td>' +
          '<td>' + escapeHtml(b.address) + '</td>' +
          '<td>' + escapeHtml(b.phone) + '</td>' +
          '<td>' + statusBadge + '</td>' +
          '<td>' + (b.qris_payload ? '<span class="badge badge-green">Terpasang</span>' : '<span class="badge badge-gray">Belum</span>') + '</td>' +
          '<td style="text-align:right;white-space:nowrap;">' +
            '<button type="button" class="btn btn-soft btn-sm" style="margin-right:6px;" onclick="openBranchQrisModal(\'' + b.id + '\')"><i data-lucide="qr-code" style="width:14px;height:14px;"></i> QRIS</button>' +
            '<button type="button" class="btn btn-secondary btn-sm" onclick="openBranchModal(\'' + b.id + '\')">Edit</button>' +
          '</td>' +
        '</tr>';
      }).join('');

      if (!rows) {
        rows = '<tr><td colspan="7" style="text-align:center;color:var(--text-muted);padding:24px;">Belum ada data cabang barbershop.</td></tr>';
      }

      var html =
        '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;">' +
          '<div>' +
            '<h2 style="font-size:1.25rem;font-weight:800;">Manajemen Cabang Barbershop</h2>' +
            '<p style="font-size:0.85rem;color:var(--text-muted);">Kelola daftar lokasi cabang dan operasional bisnis.</p>' +
          '</div>' +
          '<button type="button" class="btn btn-primary" onclick="openBranchModal()">' +
            '<i data-lucide="plus" style="width:16px;height:16px;"></i> Tambah Cabang' +
          '</button>' +
        '</div>' +
        '<div class="card">' +
          '<div class="table-responsive">' +
            '<table class="data-table">' +
              '<thead><tr><th>ID</th><th>Nama Cabang</th><th>Alamat</th><th>Telepon</th><th>Status</th><th>QRIS</th><th style="text-align:right;">Aksi</th></tr></thead>' +
              '<tbody>' + rows + '</tbody>' +
            '</table>' +
          '</div>' +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    function openBranchModal(branchId) {
      var branch = branchId ? (APP_STATE.data.branches || []).find(function(b) { return b.id === branchId; }) : null;
      var isEdit = !!branch;

      var content =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:16px;">' + (isEdit ? 'Edit Cabang' : 'Tambah Cabang Baru') + '</h3>' +
        '<form onsubmit="submitBranchForm(event, \'' + (branchId || '') + '\')">' +
          '<div class="form-group" style="margin-bottom:12px;">' +
            '<label class="form-label">Nama Cabang</label>' +
            '<input type="text" id="branchNameInput" class="form-control" value="' + (branch ? escapeHtml(branch.name) : '') + '" required>' +
          '</div>' +
          '<div class="form-group" style="margin-bottom:12px;">' +
            '<label class="form-label">Alamat Lengkap</label>' +
            '<textarea id="branchAddressInput" class="form-control" rows="2" required>' + (branch ? escapeHtml(branch.address) : '') + '</textarea>' +
          '</div>' +
          '<div class="form-group" style="margin-bottom:16px;">' +
            '<label class="form-label">Nomor Telepon</label>' +
            '<input type="text" id="branchPhoneInput" class="form-control" value="' + (branch ? escapeHtml(branch.phone) : '') + '" required>' +
          '</div>' +
          '<div style="display:flex;justify-content:flex-end;gap:8px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Cabang</button>' +
          '</div>' +
        '</form>';

      openModal(content);
    }

    function submitBranchForm(event, branchId) {
      event.preventDefault();
      var payload = {
        id: branchId,
        name: document.getElementById('branchNameInput').value,
        address: document.getElementById('branchAddressInput').value,
        phone: document.getElementById('branchPhoneInput').value
      };

      showLoading('Menyimpan data cabang...');
      google.script.run
        .withSuccessHandler(function(res) {
          hideLoading();
          if (res && (res.success || res.ok)) {
            var msg = (res.message && typeof res.message === 'object') ? (res.message.message || 'Cabang berhasil disimpan.') : (res.message || 'Cabang berhasil disimpan.');
            showToast('success', String(msg));
            closeModal();
            refreshAllData();
          } else {
            var errText = res && res.error ? (typeof res.error === 'object' ? (res.error.message || JSON.stringify(res.error)) : res.error) : 'Gagal menyimpan cabang.';
            showToast('error', String(errText));
          }
        })
        .withFailureHandler(function(err) {
          hideLoading();
          var errStr = err && err.message ? err.message : String(err);
          showToast('error', typeof errStr === 'object' ? JSON.stringify(errStr) : errStr);
        })
        .saveBranch(APP_STATE.authToken, payload);
    }


    /* =========================================================================
       KELOLA TOKO (khusus pengelola platform BarberSync)
       ========================================================================= */
    // Link booking pendek per toko (diteruskan oleh _redirects ke /booking?toko=<slug>).
    function bookingLinkFor(slug) {
      return location.href.replace(/[#?].*$/, '').replace(/[^\/]*$/, '') + 't/' + encodeURIComponent(slug);
    }
    function platformBookingLink(slug) { return bookingLinkFor(slug); }

    // Kelola Toko punya dua tab: Daftar Toko dan Pengumuman (dipisah agar tidak tercampur).
    function setPlatformView(v) { APP_STATE.platformView = v; renderPlatformPage(); window.scrollTo(0, 0); }

    function platformTabsHtml() {
      var v = APP_STATE.platformView || 'tenants';
      var hasAnn = !!APP_STATE.platformAnnouncement;
      return '<div class="pr-tabs" style="margin-bottom:16px;">' +
        '<button type="button" class="' + (v === 'tenants' ? 'on' : '') + '" onclick="setPlatformView(\'tenants\')">Daftar Toko</button>' +
        '<button type="button" class="' + (v === 'announce' ? 'on' : '') + '" onclick="setPlatformView(\'announce\')">Pengumuman' +
          (hasAnn ? ' <span title="Ada pengumuman yang sedang tampil" style="display:inline-block;width:8px;height:8px;border-radius:50%;background:#16A34A;margin-left:4px;vertical-align:middle;"></span>' : '') +
        '</button>' +
      '</div>';
    }

    function renderPlatformPage() {
      var list = APP_STATE.platformTenants;
      if ((APP_STATE.platformView || 'tenants') === 'announce') {
        document.getElementById('mainContent').innerHTML = platformTabsHtml() +
          (list ? platformAnnouncementCard()
                : '<div class="card" style="text-align:center;color:var(--text-muted);padding:24px;">Memuat pengumuman...</div>');
        if (typeof lucide !== 'undefined') lucide.createIcons();
        if (!list) loadPlatformTenants();
        return;
      }
      var head =
        '<div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;margin-bottom:16px;">' +
          '<div>' +
            '<h2 style="font-size:1.25rem;font-weight:800;">Daftar Toko</h2>' +
            '<p style="font-size:0.85rem;color:var(--text-muted);">Semua toko yang memakai BarberSync. Data tiap toko tetap terpisah.</p>' +
          '</div>' +
          '<div style="display:flex;gap:8px;">' +
            '<button type="button" class="btn btn-secondary" onclick="loadPlatformTenants()"><i data-lucide="refresh-cw" style="width:16px;height:16px;"></i> Muat Ulang</button>' +
            '<button type="button" class="btn btn-primary" onclick="openPlatformTenantModal()"><i data-lucide="plus" style="width:16px;height:16px;"></i> Daftarkan Toko Baru</button>' +
          '</div>' +
        '</div>';

      var rows;
      if (!list) {
        rows = '<tr><td colspan="9" style="text-align:center;color:var(--text-muted);padding:24px;">Memuat daftar toko...</td></tr>';
      } else if (!list.length) {
        rows = '<tr><td colspan="9" style="text-align:center;color:var(--text-muted);padding:24px;">Belum ada toko.</td></tr>';
      } else {
        rows = list.map(function(t) {
          var active = t.status === 'active';
          var badge = active ? '<span class="badge badge-green">Aktif</span>' : '<span class="badge badge-red">Nonaktif</span>';
          var owners = (t.owners || []).map(function(o) {
            return '<div>' + escapeHtml(o.name) + '</div><div style="font-size:0.78rem;color:var(--text-muted);">' + escapeHtml(o.email) + '</div>';
          }).join('') || '<span style="color:var(--text-muted);">-</span>';
          var link = platformBookingLink(t.slug);
          var action;
          var planBtn = '<button type="button" class="btn btn-secondary btn-sm" onclick="openPlatformPlanModal(\'' + escapeHtml(t.id) + '\')">Atur Paket</button> ';
          if (t.is_default) action = planBtn + '<span class="badge badge-gray">Toko utama</span>';
          else if (active) action = planBtn + '<button type="button" class="btn btn-secondary btn-sm" onclick="confirmPlatformTenantStatus(\'' + escapeHtml(t.id) + '\', \'suspended\')">Nonaktifkan</button>';
          else action = planBtn + '<button type="button" class="btn btn-primary btn-sm" onclick="confirmPlatformTenantStatus(\'' + escapeHtml(t.id) + '\', \'active\')">Aktifkan</button>';
          return '<tr data-tenant="' + escapeHtml(t.slug) + '">' +
            '<td><strong>' + escapeHtml(t.name) + '</strong><div style="font-size:0.78rem;color:var(--text-muted);">' + escapeHtml(t.id) + '</div></td>' +
            '<td><a href="' + escapeHtml(link) + '" target="_blank" rel="noopener">' + escapeHtml(t.slug) + '</a></td>' +
            '<td>' + owners + '</td>' +
            '<td>' + platformPlanCell(t) + '</td>' +
            '<td style="text-align:center;">' + Number(t.branches || 0) + '</td>' +
            '<td style="text-align:center;">' + Number(t.staff || 0) + '</td>' +
            '<td style="text-align:center;">' + Number(t.transactions_30d || 0) + '</td>' +
            '<td>' + badge + '</td>' +
            '<td style="text-align:right;white-space:nowrap;">' + action + '</td>' +
          '</tr>';
        }).join('');
      }

      document.getElementById('mainContent').innerHTML = platformTabsHtml() + head +
        '<div class="card">' +
          '<div class="table-responsive">' +
            '<table class="data-table">' +
              '<thead><tr><th>Toko</th><th>Alamat Booking</th><th>Owner</th><th>Paket</th><th style="text-align:center;">Cabang</th><th style="text-align:center;">Staf</th><th style="text-align:center;">Transaksi 30 Hari</th><th>Status</th><th style="text-align:right;">Aksi</th></tr></thead>' +
              '<tbody>' + rows + '</tbody>' +
            '</table>' +
          '</div>' +
        '</div>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin-top:10px;">Toko nonaktif: penggunanya tidak bisa masuk dan halaman booking-nya ditutup. Datanya tetap tersimpan dan kembali seperti semula bila diaktifkan lagi.</p>';
      if (typeof lucide !== 'undefined') lucide.createIcons();
      if (!list) loadPlatformTenants();
    }

    function platformAnnouncementCard() {
      var a = APP_STATE.platformAnnouncement;
      if (APP_STATE.platformTenants === null || APP_STATE.platformTenants === undefined) return '';
      var d = new Date();
      var today = d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
      var now = a
        ? '<div class="plan-banner ' + (a.level === 'warning' ? 'warn' : 'info') + '" style="margin:0 0 12px;"><span>' + escapeHtml(a.text) +
            ' <small style="font-weight:500;">(' + (a.until ? 'tampil sampai ' + escapeHtml(planDate(a.until)) : 'tampil sampai dihapus') + ')</small></span></div>'
        : '<p style="font-size:0.82rem;color:var(--text-muted);margin:0 0 12px;">Saat ini tidak ada pengumuman yang tampil.</p>';
      return '<div class="card" style="margin-bottom:16px;">' +
        '<h3 style="font-size:1.05rem;font-weight:800;">Pengumuman untuk Semua Toko</h3>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin:4px 0 12px;">Tampil sebagai pita di aplikasi semua toko dan di halaman masuk, sampai tanggal berakhir atau sampai dihapus. Contoh: jadwal pemeliharaan server atau fitur baru.</p>' +
        now +
        '<div class="form-group"><label class="form-label">Isi pengumuman</label>' +
          '<textarea id="annText" class="form-control" rows="2" maxlength="300" placeholder="Contoh: Aplikasi berhenti sebentar pada 15 Desember pukul 21.15-22.15 WIB untuk pemeliharaan server.">' + escapeHtml(a ? a.text : '') + '</textarea></div>' +
        '<div style="display:flex;gap:12px;flex-wrap:wrap;">' +
          '<div class="form-group" style="min-width:180px;"><label class="form-label">Jenis</label><select id="annLevel" class="form-control">' +
            '<option value="info"' + (a && a.level === 'warning' ? '' : ' selected') + '>Informasi (biru)</option>' +
            '<option value="warning"' + (a && a.level === 'warning' ? ' selected' : '') + '>Penting (kuning)</option></select></div>' +
          '<div class="form-group" style="min-width:180px;"><label class="form-label">Tampil sampai (opsional)</label>' +
            '<input type="date" id="annUntil" class="form-control" min="' + today + '" value="' + escapeHtml(a && a.until ? a.until : '') + '"></div>' +
        '</div>' +
        '<div style="display:flex;gap:8px;flex-wrap:wrap;">' +
          '<button type="button" class="btn btn-primary" onclick="savePlatformAnnouncement(false)">Simpan Pengumuman</button>' +
          (a ? '<button type="button" class="btn btn-secondary" onclick="savePlatformAnnouncement(true)">Hapus Pengumuman</button>' : '') +
        '</div>' +
      '</div>';
    }

    function savePlatformAnnouncement(clear) {
      var text = clear ? '' : document.getElementById('annText').value.trim();
      if (!clear && !text) { showToast('warning', 'Isi pengumuman masih kosong.'); return; }
      var payload = clear ? { text: '' } : {
        text: text,
        level: document.getElementById('annLevel').value,
        until: document.getElementById('annUntil').value
      };
      showLoading(clear ? 'Menghapus pengumuman...' : 'Menyimpan pengumuman...');
      google.script.run
        .withSuccessHandler(function(r) { hideLoading(); showToast('success', (r && r.message) || 'Tersimpan.'); loadPlatformTenants(); })
        .withFailureHandler(handleServerError)
        .platformSetAnnouncement(payload);
    }

    function loadPlatformTenants() {
      google.script.run
        .withSuccessHandler(function(res) {
          APP_STATE.platformTenants = (res && res.tenants) || [];
          APP_STATE.platformPlans = (res && res.plans) || [];
          APP_STATE.platformAnnouncement = (res && res.announcement) || null;
          renderAnnouncement(APP_STATE.platformAnnouncement);
          if (APP_STATE.activePage === 'platform') renderPlatformPage();
        })
        .withFailureHandler(function(err) {
          if (err && /Sesi (berakhir|tidak valid)/i.test(String(err.message || err))) {
            handleLogout();
            showToast('warning', 'Sesi berakhir, silakan masuk lagi.');
            return;
          }
          APP_STATE.platformTenants = [];
          if (APP_STATE.activePage === 'platform') renderPlatformPage();
          handleServerError(err);
        })
        .platformListTenants();
    }

    function platformPlanName(id) {
      var pl = (APP_STATE.platformPlans || []).find(function(x) { return x.id === id; });
      return pl ? pl.name : (id || '-');
    }
    function platformPlanCell(t) {
      var st = t.plan_status;
      var badge = st === 'expired' ? '<span class="badge badge-red">Habis</span>'
        : st === 'grace' ? '<span class="badge badge-amber">Masa tenggang</span>'
        : t.is_trial ? '<span class="badge badge-blue">Masa coba</span>' : '<span class="badge badge-green">Aktif</span>';
      var extra = [];
      if (Number(t.extra_branches) > 0) extra.push('+' + Number(t.extra_branches) + ' cabang');
      if (Number(t.extra_staff) > 0) extra.push('+' + Number(t.extra_staff) + ' staf');
      if (Number(t.discount_pct) > 0) extra.push('diskon ' + Number(t.discount_pct) + '%');
      return '<strong>' + escapeHtml(platformPlanName(t.plan)) + '</strong> ' + badge +
        '<div style="font-size:0.78rem;color:var(--text-muted);white-space:nowrap;">' + (t.plan_until ? 's.d. ' + escapeHtml(planDate(t.plan_until)) : 'Tanpa batas waktu') + '</div>' +
        (extra.length ? '<div style="font-size:0.78rem;color:var(--text-muted);">' + escapeHtml(extra.join(', ')) + '</div>' : '');
    }

    function openPlatformPlanModal(tenantId) {
      var t = (APP_STATE.platformTenants || []).find(function(x) { return x.id === tenantId; });
      if (!t) return;
      APP_STATE.ppYearly = false;
      // Pilihan paket berupa kartu (bukan daftar pilihan bawaan HP) agar mudah dibaca dan dipilih.
      var cards = (APP_STATE.platformPlans || []).map(function(pl) {
        var on = pl.id === t.plan;
        var detail = pl.is_public
          ? '<div class="pp-price">' + platformPlanPriceHtml(pl) + '</div>' +
            '<div class="pp-lim">' + pl.max_branches + ' cabang · ' + pl.max_staff + ' staf</div>'
          : '<div class="pp-price pp-free">Gratis</div><div class="pp-lim">Toko sendiri · tanpa batas</div>';
        return '<button type="button" class="pp-opt' + (on ? ' on' : '') + '" data-plan="' + escapeHtml(pl.id) + '" aria-pressed="' + on + '" onclick="selectPlatformPlan(\'' + escapeHtml(pl.id) + '\')">' +
          '<span class="pp-check"><i data-lucide="check" style="width:14px;height:14px;"></i></span>' +
          '<div class="pp-name">' + escapeHtml(pl.name) + (pl.id === 'pro' ? ' <span class="pp-tag">Populer</span>' : '') + '</div>' + detail +
        '</button>';
      }).join('');
      var num = function(id, label, val, attrs) {
        return '<div class="form-group" style="margin-bottom:12px;"><label class="form-label" for="' + id + '">' + label + '</label>' +
          '<input type="number" inputmode="numeric" id="' + id + '" class="form-control" value="' + Number(val || 0) + '" oninput="updatePlatformPlanSummary()" ' + attrs + '></div>';
      };
      var content =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">Atur Paket: ' + escapeHtml(t.name) + '</h3>' +
        '<p style="font-size:0.82rem;color:var(--text-muted);margin-bottom:14px;">Lewat tanggal berakhir, toko masih berjalan normal 7 hari (masa tenggang). Setelah itu aplikasinya hanya bisa dilihat sampai diperpanjang; datanya tidak dihapus.</p>' +
        '<form id="platformPlanForm" onsubmit="submitPlatformPlanForm(event, \'' + escapeHtml(t.id) + '\')">' +
          '<div class="form-group" style="margin-bottom:14px;"><label class="form-label">Paket</label>' +
            '<div class="pp-period" role="group" aria-label="Periode bayar">' +
              '<button type="button" id="ppPerM" class="on" aria-pressed="true" onclick="setPlatformPlanPeriod(false)">Bulanan</button>' +
              '<button type="button" id="ppPerY" aria-pressed="false" onclick="setPlatformPlanPeriod(true)">Tahunan <small>gratis 2 bulan</small></button>' +
            '</div>' +
            '<input type="hidden" id="ppPlan" value="' + escapeHtml(t.plan || '') + '">' +
            '<div class="plan-pick">' + cards + '</div></div>' +
          '<div class="form-group" style="margin-bottom:6px;"><label class="form-label" for="ppUntil">Berlaku sampai</label>' +
            '<input type="date" id="ppUntil" class="form-control" value="' + escapeHtml(t.plan_until || '') + '">' +
            '<div style="font-size:0.76rem;color:var(--text-muted);margin-top:4px;">Kosongkan untuk tanpa batas waktu.</div></div>' +
          '<div style="display:flex;gap:6px;flex-wrap:wrap;margin-bottom:12px;">' +
            '<button type="button" class="btn btn-secondary btn-sm" onclick="extendPlatformPlan(1)">+1 bulan</button>' +
            '<button type="button" class="btn btn-secondary btn-sm" onclick="extendPlatformPlan(12)">+1 tahun</button>' +
            '<button type="button" class="btn btn-secondary btn-sm" onclick="document.getElementById(\'ppUntil\').value=\'\'">Tanpa batas</button>' +
          '</div>' +
          '<label style="display:flex;gap:8px;align-items:center;margin-bottom:12px;font-size:0.9rem;"><input type="checkbox" id="ppTrial"' + (t.is_trial ? ' checked' : '') + '> Masih masa coba gratis</label>' +
          '<div style="font-weight:700;font-size:0.85rem;margin:4px 0 8px;">Tambahan &amp; diskon</div>' +
          '<div style="display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px;">' +
            num('ppExtraBranches', 'Tambah cabang', t.extra_branches, 'min="0" max="99"') +
            num('ppExtraStaff', 'Tambah staf', t.extra_staff, 'min="0" max="999"') +
            num('ppDiscount', 'Diskon (%)', t.discount_pct, 'min="0" max="100"') +
          '</div>' +
          '<div id="ppSummary" class="pp-summary"></div>' +
          '<div class="form-group" style="margin-bottom:12px;"><label class="form-label" for="ppNote">Catatan</label>' +
            '<input type="text" id="ppNote" class="form-control" maxlength="300" value="' + escapeHtml(t.plan_note || '') + '" placeholder="Mis. 10 toko pertama, bayar transfer 10 Des"></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;margin-top:8px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Paket</button>' +
          '</div>' +
        '</form>';
      openModal(content);
      updatePlatformPlanSummary();
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    // Harga tahunan = 10x harga bulanan (bayar 10 bulan, dapat 12 bulan), sama seperti halaman /mulai.
    function platformPlanPriceHtml(pl) {
      var m = Number(pl.price_month) || 0;
      return '<span class="pp-amt">' + formatRupiah(APP_STATE.ppYearly ? m * 10 : m) + '</span><small>/' + (APP_STATE.ppYearly ? 'thn' : 'bln') + '</small>';
    }

    function setPlatformPlanPeriod(yearly) {
      APP_STATE.ppYearly = !!yearly;
      ['ppPerM', 'ppPerY'].forEach(function(id, i) {
        var b = document.getElementById(id), on = (i === 1) === APP_STATE.ppYearly;
        if (b) { b.classList.toggle('on', on); b.setAttribute('aria-pressed', String(on)); }
      });
      var opts = document.querySelectorAll('.plan-pick .pp-opt');
      for (var i = 0; i < opts.length; i++) {
        var pl = (APP_STATE.platformPlans || []).find(function(x) { return x.id === opts[i].getAttribute('data-plan'); });
        var el = opts[i].querySelector('.pp-price');
        if (pl && pl.is_public && el) el.innerHTML = platformPlanPriceHtml(pl);
      }
      updatePlatformPlanSummary();
    }

    function selectPlatformPlan(id) {
      document.getElementById('ppPlan').value = id;
      var opts = document.querySelectorAll('.plan-pick .pp-opt');
      for (var i = 0; i < opts.length; i++) {
        var on = opts[i].getAttribute('data-plan') === id;
        opts[i].classList.toggle('on', on);
        opts[i].setAttribute('aria-pressed', String(on));
      }
      updatePlatformPlanSummary();
    }

    // Perkiraan tagihan per bulan (atau per tahun = 10 bulan): harga paket setelah diskon + tambahan cabang/staf
    // (harga tambahan sesuai halaman /mulai: Rp99.000/cabang, Rp15.000/staf; diskon toko juga berlaku untuk tambahan cabang).
    function updatePlatformPlanSummary() {
      var box = document.getElementById('ppSummary');
      if (!box) return;
      var id = document.getElementById('ppPlan').value;
      var pl = (APP_STATE.platformPlans || []).find(function(x) { return x.id === id; });
      if (!pl || !pl.is_public) { box.innerHTML = ''; box.style.display = 'none'; return; }
      var n = function(elId) { return Math.max(0, Number(document.getElementById(elId).value) || 0); };
      var disc = Math.min(100, n('ppDiscount'));
      var base = Number(pl.price_month) || 0, eb = n('ppExtraBranches'), es = n('ppExtraStaff');
      var mult = APP_STATE.ppYearly ? 10 : 1;
      base = base * mult;
      var planNet = base * (100 - disc) / 100;
      var branchNet = eb * 99000 * mult * (100 - disc) / 100;
      var staffCost = es * 15000 * mult;
      var total = planNet + branchNet + staffCost;
      var row = function(label, val) { return '<div class="pp-row"><span>' + label + '</span><span>' + val + '</span></div>'; };
      box.style.display = '';
      box.innerHTML =
        row('Paket ' + escapeHtml(pl.name), formatRupiah(base)) +
        (disc ? row('Diskon ' + disc + '%', '− ' + formatRupiah(base - planNet)) : '') +
        (eb ? row('Tambah ' + eb + ' cabang' + (disc ? ' (diskon ' + disc + '%)' : ''), formatRupiah(branchNet)) : '') +
        (es ? row('Tambah ' + es + ' staf', formatRupiah(staffCost)) : '') +
        '<div class="pp-row pp-total"><span>Perkiraan tagihan / ' + (mult === 10 ? 'tahun' : 'bulan') + '</span><span>' + formatRupiah(total) + '</span></div>' +
        (mult === 10 ? '<div class="pp-cap">Bayar 10 bulan, aktif 12 bulan (setara ' + formatRupiah(Math.round(total / 12)) + ' / bulan). Tekan "+1 tahun" untuk memperpanjang.</div>' : '') +
        '<div class="pp-cap">Batas toko: ' + (pl.max_branches + eb) + ' cabang · ' + (pl.max_staff + es) + ' staf</div>';
    }

    function extendPlatformPlan(months) {
      var el = document.getElementById('ppUntil');
      var now = new Date(); now.setHours(0, 0, 0, 0);
      var base = el.value ? new Date(el.value + 'T00:00:00') : now;
      if (base < now) base = now;
      base.setMonth(base.getMonth() + months);
      el.value = base.getFullYear() + '-' + String(base.getMonth() + 1).padStart(2, '0') + '-' + String(base.getDate()).padStart(2, '0');
      document.getElementById('ppTrial').checked = false;
    }

    function submitPlatformPlanForm(event, tenantId) {
      event.preventDefault();
      var payload = {
        tenant_id: tenantId,
        plan: document.getElementById('ppPlan').value,
        plan_until: document.getElementById('ppUntil').value,
        is_trial: document.getElementById('ppTrial').checked,
        extra_branches: document.getElementById('ppExtraBranches').value,
        extra_staff: document.getElementById('ppExtraStaff').value,
        discount_pct: document.getElementById('ppDiscount').value,
        plan_note: document.getElementById('ppNote').value
      };
      showLoading('Menyimpan paket...');
      google.script.run
        .withSuccessHandler(function(r) {
          hideLoading();
          closeModal();
          showToast('success', (r && r.message) || 'Paket toko berhasil disimpan.');
          loadPlatformTenants();
        })
        .withFailureHandler(handleServerError)
        .platformSetTenantPlan(payload);
    }

    function openPlatformTenantModal() {
      var field = function(id, label, type, hint, attrs, optional, extra) {
        return '<div class="form-group" style="margin-bottom:12px;">' +
          '<label class="form-label" for="' + id + '">' + label +
            (optional ? ' <span style="font-weight:500;color:var(--text-muted);">(opsional)</span>' : '') + '</label>' +
          (extra ? '<div style="display:flex;gap:8px;">' : '') +
          '<input type="' + type + '" id="' + id + '" class="form-control" ' + (attrs || '') + (extra ? ' style="flex:1;min-width:0;"' : '') + '>' +
          (extra ? extra + '</div>' : '') +
          (hint ? '<div style="font-size:0.76rem;color:var(--text-muted);margin-top:4px;">' + hint + '</div>' : '') +
        '</div>';
      };
      var content =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">Daftarkan Toko Baru</h3>' +
        '<p style="font-size:0.82rem;color:var(--text-muted);margin-bottom:14px;">Toko baru langsung punya satu cabang, akun Owner, dan hak akses bawaan, serta otomatis mendapat <b>masa coba Pro 14 hari</b>. Layanan dan staf diisi sendiri oleh Owner-nya.</p>' +
        '<form id="platformTenantForm" onsubmit="submitPlatformTenantForm(event)">' +
          '<div style="font-weight:700;font-size:0.85rem;margin:4px 0 8px;">Data toko</div>' +
          field('ptName', 'Nama Toko', 'text', '', 'required maxlength="80" placeholder="Contoh: Gentlemen Barbershop" oninput="suggestPlatformSlug()"') +
          field('ptSlug', 'Alamat Booking', 'text', 'Huruf kecil, angka, dan tanda minus; 3–40 karakter. Link booking: <span id="ptSlugPreview">-</span>', 'required minlength="3" maxlength="40" placeholder="Terisi otomatis dari nama toko" autocapitalize="off" pattern="[a-z0-9]([a-z0-9\\-]*[a-z0-9])?" oninput="this.dataset.touched=1;updatePlatformSlugPreview()"') +
          field('ptPhone', 'Telepon / WhatsApp Toko', 'tel', 'Dipakai untuk mengirim info login ke Owner lewat WhatsApp.', 'maxlength="30" inputmode="tel" autocomplete="off" placeholder="Contoh: 081234567890"', true) +
          field('ptAddress', 'Alamat Toko', 'text', '', 'maxlength="200" placeholder="Contoh: Jl. Kemang Raya No. 10, Jakarta"', true) +
          field('ptBranch', 'Nama Cabang Pertama', 'text', 'Kosongkan untuk "Cabang Utama".', 'maxlength="80" placeholder="Contoh: Cabang Kemang"', true) +
          '<div style="font-weight:700;font-size:0.85rem;margin:14px 0 8px;">Akun Owner toko</div>' +
          field('ptOwnerName', 'Nama Owner', 'text', '', 'required maxlength="80" placeholder="Contoh: Andi Pratama"') +
          field('ptOwnerEmail', 'Email Owner', 'email', 'Dipakai Owner untuk masuk aplikasi.', 'required autocomplete="off" autocapitalize="off" inputmode="email" placeholder="Contoh: andi@gmail.com"') +
          field('ptOwnerPass', 'Password Awal Owner', 'text', PASS_RULE_TEXT + '. Sampaikan ke Owner dan minta ia menggantinya.', 'required minlength="8" autocomplete="new-password" autocapitalize="off" spellcheck="false" placeholder="Ketik sendiri atau tekan Buat otomatis"', false,
            '<button type="button" class="btn btn-soft" style="white-space:nowrap;" onclick="fillPlatformOwnerPassword()">Buat otomatis</button>') +
          '<div style="display:flex;justify-content:flex-end;gap:8px;margin-top:16px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Daftarkan Toko</button>' +
          '</div>' +
        '</form>';
      openModal(content);
      updatePlatformSlugPreview();
    }

    // Password acak 10 karakter: huruf dan angka (tanpa yang mirip: 0/O, 1/l/I), pasti ada huruf dan angka.
    function generateOwnerPassword() {
      var letters = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ', digits = '23456789', all = letters + digits;
      var rnd = function(n) {
        if (window.crypto && crypto.getRandomValues) { var a = new Uint32Array(1); crypto.getRandomValues(a); return a[0] % n; }
        return Math.floor(Math.random() * n);
      };
      var pass;
      do {
        pass = '';
        for (var i = 0; i < 10; i++) pass += all.charAt(rnd(all.length));
      } while (passwordProblem(pass));
      return pass;
    }

    function fillPlatformOwnerPassword() {
      var el = document.getElementById('ptOwnerPass');
      if (!el) return;
      el.value = generateOwnerPassword();
      el.focus();
    }

    function suggestPlatformSlug() {
      var slugEl = document.getElementById('ptSlug');
      if (!slugEl || slugEl.dataset.touched) return;
      slugEl.value = String(document.getElementById('ptName').value || '').toLowerCase()
        .normalize('NFD').replace(/[̀-ͯ]/g, '')
        .replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40).replace(/-+$/, '');
      updatePlatformSlugPreview();
    }

    function updatePlatformSlugPreview() {
      var el = document.getElementById('ptSlugPreview');
      var slug = (document.getElementById('ptSlug') || {}).value || '';
      if (el) el.textContent = slug ? platformBookingLink(slug.trim().toLowerCase()) : '-';
    }

    function submitPlatformTenantForm(event) {
      event.preventDefault();
      var v = function(id) { return String(document.getElementById(id).value || '').trim(); };
      var payload = {
        name: v('ptName'),
        slug: v('ptSlug').toLowerCase(),
        phone: v('ptPhone'),
        address: v('ptAddress'),
        branch_name: v('ptBranch'),
        owner_name: v('ptOwnerName'),
        owner_email: v('ptOwnerEmail').toLowerCase(),
        owner_password: v('ptOwnerPass')
      };
      var passErr = passwordProblem(payload.owner_password, 'Password Owner');
      if (passErr) { showToast('warning', passErr); return; }

      showLoading('Mendaftarkan toko baru...');
      google.script.run
        .withSuccessHandler(function(res) {
          hideLoading();
          closeModal();
          APP_STATE.platformTenants = null;
          if (APP_STATE.activePage === 'platform') renderPlatformPage();
          var link = platformBookingLink(res && res.slug ? res.slug : payload.slug);
          var appLink = location.href.replace(/[#?].*$/, '');
          var infoText = 'Halo ' + payload.owner_name + ', toko ' + payload.name + ' sudah aktif di BarberSync Pro ' +
            '(masa coba Pro 14 hari).\n\n' +
            'Masuk aplikasi: ' + appLink + '\n' +
            'Email: ' + payload.owner_email + '\n' +
            'Password awal: ' + payload.owner_password + '\n' +
            'Link booking pelanggan: ' + link + '\n\n' +
            'Mohon segera ganti password setelah masuk.';
          APP_STATE.newTenantInfo = infoText;
          var waUrl = 'https://wa.me/' + waPhone(payload.phone) + '?text=' + encodeURIComponent(infoText);
          Swal.fire({
            icon: 'success',
            title: 'Toko berhasil didaftarkan',
            html: '<div style="text-align:left;font-size:0.9rem;line-height:1.6;">' +
              '<p><b>' + escapeHtml(payload.name) + '</b> sudah aktif. Kirimkan info ini ke Owner-nya:</p>' +
              '<p style="margin-top:8px;">Masuk aplikasi: ' + escapeHtml(appLink) + '<br>' +
              'Email: ' + escapeHtml(payload.owner_email) + '<br>' +
              'Password awal: ' + escapeHtml(payload.owner_password) + '<br>' +
              'Link booking pelanggan: ' + escapeHtml(link) + '</p>' +
              '<div style="display:flex;flex-wrap:wrap;gap:8px;margin-top:12px;">' +
                '<button type="button" class="btn btn-soft" onclick="copyNewTenantInfo(this)">Salin info</button>' +
                '<a class="btn btn-soft" target="_blank" rel="noopener" href="' + escapeHtml(waUrl) + '">Kirim ke WhatsApp Owner</a>' +
              '</div>' +
              (payload.phone ? '' : '<p style="margin-top:6px;font-size:0.8rem;color:var(--text-muted);">Telepon toko kosong: WhatsApp akan meminta Anda memilih kontak.</p>') +
              '<p style="margin-top:8px;color:var(--text-muted);">Password ini tidak bisa dilihat lagi setelah jendela ini ditutup.</p>' +
            '</div>',
            confirmButtonText: 'Selesai'
          });
        })
        .withFailureHandler(handleServerError)
        .platformCreateTenant(payload);
    }

    function copyNewTenantInfo(btn) {
      var text = APP_STATE.newTenantInfo || '';
      var done = function() { if (btn) btn.textContent = 'Tersalin ✓'; };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(done, function() { window.prompt('Salin info ini:', text); });
      } else {
        window.prompt('Salin info ini:', text);
      }
    }

    function confirmPlatformTenantStatus(tenantId, status) {
      var t = (APP_STATE.platformTenants || []).find(function(x) { return x.id === tenantId; });
      if (!t) return;
      var off = status === 'suspended';
      Swal.fire({
        icon: off ? 'warning' : 'question',
        title: (off ? 'Nonaktifkan ' : 'Aktifkan kembali ') + t.name + '?',
        text: off
          ? 'Semua pengguna toko ini tidak bisa masuk dan halaman booking-nya ditutup. Data tidak dihapus.'
          : 'Pengguna toko ini bisa masuk lagi dan halaman booking-nya dibuka kembali.',
        showCancelButton: true,
        confirmButtonText: off ? 'Ya, nonaktifkan' : 'Ya, aktifkan',
        cancelButtonText: 'Batal',
        confirmButtonColor: off ? '#DC2626' : undefined
      }).then(function(r) {
        if (!r.isConfirmed) return;
        showLoading(off ? 'Menonaktifkan toko...' : 'Mengaktifkan toko...');
        google.script.run
          .withSuccessHandler(function() {
            hideLoading();
            showToast('success', off ? 'Toko dinonaktifkan.' : 'Toko aktif kembali.');
            loadPlatformTenants();
          })
          .withFailureHandler(handleServerError)
          .platformSetTenantStatus(tenantId, status);
      });
    }

    /* =========================================================================
       1. MODUL DASHBOARD
       ========================================================================= */
    /* =========================================================================
       SHIFT KERJA (buka / tutup shift barber)
       ========================================================================= */
    APP_STATE.shiftDate = '';

    function getMyStaffRow() {
      var me = APP_STATE.currentUser || {};
      return (APP_STATE.data.barbers || []).find(function(b) { return b.user_id && String(b.user_id) === String(me.id); }) || null;
    }
    function shiftsOf(barberId) {
      return (APP_STATE.data.barberShifts || []).filter(function(s) { return s.barber_id === barberId; });
    }
    function openShiftOf(barberId) {
      return shiftsOf(barberId).filter(function(s) { return !s.closed_at; }).pop() || null;
    }
    // Status shift terbuka barber mana pun (juga untuk Kasir/barber yang hanya menerima data shift
    // miliknya sendiri): { barber_id, branch_id, opened_at } atau null.
    function openShiftStatusOf(barberId) {
      var own = openShiftOf(barberId);
      if (own) return { barber_id: own.barber_id, branch_id: own.branch_id, opened_at: own.opened_at };
      return (APP_STATE.data.openShifts || []).filter(function(s) { return String(s.barber_id) === String(barberId); }).pop() || null;
    }
    function wibTime(iso) {
      if (!iso) return '-';
      try { return new Date(iso).toLocaleTimeString('id-ID', { timeZone: 'Asia/Jakarta', hour: '2-digit', minute: '2-digit', hour12: false }).replace('.', ':'); }
      catch (e) { return String(iso).slice(11, 16); }
    }
    function durText(min) {
      min = Math.max(0, Math.round(Number(min || 0)));
      return Math.floor(min / 60) + ' j ' + (min % 60) + ' m';
    }
    function liveMinutes(s) {
      if (s.closed_at) return Number(s.duration_minutes || 0);
      return Math.max(0, Math.round((Date.now() - new Date(s.opened_at).getTime()) / 60000));
    }
    function shortDate(d) {
      var p = String(d || '').split('-');
      return p.length === 3 ? Number(p[2]) + ' ' + ID_MONTHS[Number(p[1]) - 1] + ' ' + p[0] : d;
    }
    function mapLink(lat, lng, label) {
      if (lat == null || lng == null || lat === '' || lng === '') return '';
      return '<a href="https://www.google.com/maps?q=' + Number(lat) + ',' + Number(lng) + '" target="_blank" rel="noopener" class="shift-loc"><i data-lucide="map-pin" style="width:12px;height:12px;"></i> ' + label + '</a>';
    }

    function getShiftLocation() {
      return new Promise(function(resolve) {
        if (!navigator.geolocation) return resolve({});
        var done = false;
        var t = setTimeout(function() { if (!done) { done = true; resolve({}); } }, 8000);
        navigator.geolocation.getCurrentPosition(function(p) {
          if (done) return; done = true; clearTimeout(t);
          resolve({ lat: p.coords.latitude, lng: p.coords.longitude, acc: Math.round(p.coords.accuracy || 0) });
        }, function() { if (done) return; done = true; clearTimeout(t); resolve({}); },
        { enableHighAccuracy: true, timeout: 7500, maximumAge: 60000 });
      });
    }

    function doShift(action, barberId) {
      var me = getMyStaffRow();
      var self = !barberId || (me && me.id === barberId);
      var bid = self ? '' : barberId;
      var isOpen = action === 'open';
      var who = self ? '' : ' &middot; ' + escapeHtml(getBarberName(barberId));
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">' + (isOpen ? 'Buka Shift' : 'Tutup Shift') + who + '</h3>' +
        '<div style="font-size:0.84rem;color:var(--text-muted);margin-bottom:14px;">' +
          (isOpen
            ? 'Hitung uang tunai yang ada di laci kas ' + (self ? 'Anda' : 'barber ini') + ' sebelum mulai bekerja (termasuk uang kembalian). Isi 0 jika laci kosong.'
            : 'Hitung semua uang fisik di laci kas ' + (self ? 'Anda' : 'barber ini') + ', lalu masukkan jumlahnya. Jumlah yang seharusnya baru ditampilkan setelah hitungan disimpan.') +
        '</div>' +
        (isOpen ? '' : '<div id="shTipInfo" style="display:none;background:#E8F6EE;border:1px solid #B5E0C7;color:#1F5E3B;border-radius:var(--radius-sm);padding:10px 12px;margin-bottom:12px;font-size:0.84rem;"></div>') +
        '<form onsubmit="submitShift(event, \'' + action + '\', \'' + bid + '\')">' +
          '<div class="form-group"><label class="form-label">' + (isOpen ? 'Modal awal laci kas (Rp)' : 'Uang fisik di laci kas (Rp)' + ' &ndash; setelah tip diambil') + '</label>' +
            '<input type="number" id="shCash" class="form-control" min="0" step="1" inputmode="numeric" required placeholder="Contoh: 200000" oninput="shiftCashPreview(this.value)">' +
            '<div id="shCashPreview" style="font-size:0.8rem;color:var(--text-muted);margin-top:4px;"></div></div>' +
          '<div class="form-group"><label class="form-label">Catatan (opsional)</label><input type="text" id="shNoteIn" class="form-control" maxlength="200"></div>' +
          (isOpen ? '' : '<div style="font-size:0.78rem;color:var(--text-muted);margin-bottom:12px;">Setelah shift ditutup, ' + (self ? 'Anda' : 'barber ini') + ' tidak bisa lagi dicatat melayani sampai buka shift lagi.</div>') +
          '<div style="display:flex;gap:8px;justify-content:flex-end;"><button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
          '<button type="submit" class="btn btn-primary">' + (isOpen ? 'Buka Shift' : 'Simpan & Tutup Shift') + '</button></div>' +
        '</form>';
      openModal(html);
      setTimeout(function() { var el = document.getElementById('shCash'); if (el) el.focus(); }, 50);
      if (!isOpen) {
        google.script.run
          .withSuccessHandler(function(t) {
            var box = document.getElementById('shTipInfo');
            if (!box || !t || !(Number(t.tips_total) > 0)) return;
            box.innerHTML = '<b>Ambil dulu uang tip ' + formatRupiah(t.tips_total) + '</b> (' + Number(t.tips_count) + ' transaksi) dari laci untuk ' + (self ? 'Anda' : escapeHtml(getBarberName(barberId))) +
              '. Jika uang di laci tidak cukup, ambil semuanya; kekurangannya tercatat di laporan untuk dibayar Owner. Setelah itu hitung sisa uang di laci.';
            box.style.display = 'block';
          })
          .withFailureHandler(function() {})
          .shiftPendingTips(APP_STATE.authToken, bid);
      }
    }

    function shiftCashPreview(v) {
      var el = document.getElementById('shCashPreview');
      if (el) el.textContent = v === '' ? '' : formatRupiah(v);
    }

    function submitShift(event, action, barberId) {
      event.preventDefault();
      var raw = document.getElementById('shCash').value;
      var note = document.getElementById('shNoteIn').value;
      if (raw === '' || isNaN(Number(raw)) || Number(raw) < 0) { showToast('warning', 'Isi jumlah uang di laci kas dengan benar.'); return; }
      var isOpen = action === 'open';
      closeModal();
      showLoading(isOpen ? 'Membuka shift...' : 'Menutup shift...');
      (!barberId ? getShiftLocation() : Promise.resolve({})).then(function(loc) {
        var payload = { barber_id: barberId || '', lat: loc.lat, lng: loc.lng, acc: loc.acc, note: note };
        payload[isOpen ? 'opening_cash' : 'closing_cash'] = Number(raw);
        google.script.run
          .withSuccessHandler(function(r) {
            showToast('success', r.message);
            APP_STATE.payrollCache = null;
            refreshAllData(false);
            if (!isOpen && r.id) openShiftReport(r.id, true);
          })
          .withFailureHandler(handleServerError)
          [isOpen ? 'shiftOpen' : 'shiftClose'](APP_STATE.authToken, payload);
      });
    }

    /* ---------- Laporan tutup shift ---------- */
    APP_STATE.shiftReport = null;

    function openShiftReport(id, quiet) {
      if (!quiet) showLoading('Memuat laporan shift...');
      google.script.run
        .withSuccessHandler(function(r) { if (!quiet) hideLoading(); APP_STATE.shiftReport = r; openModal(shiftReportHtml(r)); })
        .withFailureHandler(handleServerError)
        .shiftReport(APP_STATE.authToken, id);
    }

    function shiftDiffLabel(d) {
      d = Number(d || 0);
      if (d === 0) return 'Pas';
      return (d > 0 ? 'Lebih ' : 'Kurang ') + formatRupiah(Math.abs(d));
    }

    function shiftReportHtml(r) {
      var line = function(a, b, strong) { return '<div class="pr-line' + (strong ? ' strong' : '') + '"><span>' + a + '</span><b>' + b + '</b></div>'; };
      var hr = '<hr style="border:none;border-top:1px dashed var(--border);margin:8px 0;">';
      var list = function(arr) {
        return (arr || []).map(function(x) { return line(escapeHtml(x.name) + ' &times;' + Number(x.qty || 0), formatRupiah(x.amount)); }).join('');
      };
      var closed = !!r.closed_at;
      var counted = r.closing_cash !== null && r.closing_cash !== undefined;
      var diff = Number(r.cash_diff || 0);
      var diffColor = diff === 0 ? 'var(--success, #1F9D55)' : 'var(--danger)';
      var html =
        '<div id="shiftReportBox">' +
          '<div style="text-align:center;margin-bottom:12px;"><div style="font-weight:800;font-size:1.05rem;">' + escapeHtml(r.shop_name || 'BarberSync') + '</div>' +
          '<div style="font-size:0.8rem;color:var(--text-muted);">Laporan ' + (closed ? 'Tutup' : 'Sementara') + ' Shift &middot; ' + escapeHtml(shortDate(r.shift_date)) + '</div></div>' +
          line('Nama', escapeHtml(r.barber_name || '-')) +
          (r.branch_id ? line('Cabang', escapeHtml(getBranchName(r.branch_id))) : '') +
          line('Jam kerja', wibTime(r.opened_at) + ' &ndash; ' + (closed ? wibTime(r.closed_at) : 'bertugas') + ' (' + durText(r.duration_minutes) + ')') +
          hr +
          line('Jumlah transaksi', Number(r.trx_count || 0)) +
          (r.by_method || []).map(function(m) { return line(escapeHtml(m.method) + ' (' + m.count + ')', formatRupiah(m.amount)); }).join('') +
          line('Total pendapatan', formatRupiah(r.total), true) +
          (Number(r.tips_total) > 0 ? line('Tip diterima (' + Number(r.tips_count) + ')', formatRupiah(r.tips_total)) : '') +
          line('Komisi', formatRupiah(r.commission)) +
          ((r.services || []).length ? hr + '<div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">LAYANAN</div>' + list(r.services) : '') +
          ((r.products || []).length ? hr + '<div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">PRODUK</div>' + list(r.products) : '') +
          hr +
          '<div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">LACI KAS (TUNAI)</div>' +
          line('Modal awal', r.opening_cash === null || r.opening_cash === undefined ? '-' : formatRupiah(r.opening_cash)) +
          line('Penjualan tunai', formatRupiah(r.cash_sales)) +
          (Number(r.tips_cash) > 0 ? line('Tip tunai masuk laci', formatRupiah(r.tips_cash)) : '') +
          (Number(r.tips_total) > 0 ? line('Tip diambil barber', '-' + formatRupiah(r.tips_total)) : '') +
          line('Seharusnya di laci', formatRupiah(r.expected_cash), true) +
          (Number(r.tips_unpaid) > 0 ? '<div class="pr-line strong" style="color:#B7791F;"><span>Tip belum terbayar (uang laci kurang)</span><b>' + formatRupiah(r.tips_unpaid) + '</b></div>' +
            '<div style="font-size:0.74rem;color:var(--text-muted);">Bayarkan kekurangan tip ini dari kas toko.</div>' : '') +
          (counted
            ? line('Uang fisik dihitung', formatRupiah(r.closing_cash), true) +
              '<div class="pr-line strong" style="color:' + diffColor + ';"><span>Selisih</span><b>' + shiftDiffLabel(diff) + '</b></div>'
            : '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:4px;">' + (closed ? 'Uang fisik tidak dihitung (shift ditutup otomatis/dikoreksi).' : 'Shift masih berjalan.') + '</div>') +
          (r.close_note ? '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:6px;">Catatan: ' + escapeHtml(r.close_note) + '</div>' : '') +
        '</div>' +
        '<div style="display:flex;gap:8px;justify-content:flex-end;margin-top:16px;flex-wrap:wrap;">' +
          '<button type="button" class="btn btn-secondary" onclick="closeModal()">Tutup</button>' +
          '<a class="btn btn-soft" target="_blank" rel="noopener" href="https://wa.me/?text=' + encodeURIComponent(shiftReportText(r)) + '">Kirim WhatsApp</a>' +
          '<button type="button" class="btn btn-primary" onclick="printShiftReport()">Cetak</button>' +
        '</div>';
      return html;
    }

    function shiftReportText(r) {
      var L = function(a, b) { return a + ': ' + b; };
      var t = ['*LAPORAN ' + (r.closed_at ? 'TUTUP' : 'SEMENTARA') + ' SHIFT - ' + (r.shop_name || 'BarberSync') + '*',
        L('Tanggal', shortDate(r.shift_date)), L('Nama', r.barber_name || '-'),
        L('Jam', wibTime(r.opened_at) + ' - ' + (r.closed_at ? wibTime(r.closed_at) : 'bertugas') + ' (' + durText(r.duration_minutes) + ')'), '',
        L('Transaksi', Number(r.trx_count || 0))];
      (r.by_method || []).forEach(function(m) { t.push(L(m.method + ' (' + m.count + ')', formatRupiah(m.amount))); });
      t.push(L('*Total pendapatan*', formatRupiah(r.total)), L('Komisi', formatRupiah(r.commission)));
      if (Number(r.tips_total) > 0) t.push(L('Tip diterima', formatRupiah(r.tips_total)));
      t.push('', '*Laci kas (tunai)*',
        L('Modal awal', r.opening_cash == null ? '-' : formatRupiah(r.opening_cash)), L('Penjualan tunai', formatRupiah(r.cash_sales)));
      if (Number(r.tips_cash) > 0) t.push(L('Tip tunai masuk laci', formatRupiah(r.tips_cash)));
      if (Number(r.tips_total) > 0) t.push(L('Tip diambil barber', '-' + formatRupiah(r.tips_total)));
      t.push(L('Seharusnya', formatRupiah(r.expected_cash)));
      if (Number(r.tips_unpaid) > 0) t.push(L('*Tip belum terbayar (laci kurang)*', formatRupiah(r.tips_unpaid)));
      if (r.closing_cash != null) t.push(L('Dihitung', formatRupiah(r.closing_cash)), L('*Selisih*', shiftDiffLabel(r.cash_diff)));
      if (r.close_note) t.push('Catatan: ' + r.close_note);
      return t.join('\n');
    }

    function printShiftReport() {
      var box = document.getElementById('shiftReportBox');
      if (!box) return;
      var w = window.open('', '_blank');
      if (!w) { showToast('warning', 'Pop-up diblokir browser. Izinkan pop-up untuk mencetak.'); return; }
      w.document.write('<!doctype html><html><head><meta charset="utf-8"><title>Laporan Shift</title><style>' +
        'body{font-family:Arial,sans-serif;max-width:420px;margin:24px auto;color:#111;font-size:14px}' +
        '.pr-line{display:flex;justify-content:space-between;gap:12px;padding:4px 0}.pr-line.strong{font-weight:700;font-size:15px}' +
        'hr{border:none;border-top:1px dashed #999}</style></head><body>' + box.innerHTML +
        '<script>window.onload=function(){window.print();}<\/script></body></html>');
      w.document.close();
    }

    function myShiftCardHtml(compact) {
      var me = getMyStaffRow();
      if (!me) return '';
      var open = openShiftOf(me.id);
      var today = APP_STATE.data.serverDate || '';
      var todays = shiftsOf(me.id).filter(function(s) { return String(s.shift_date) === today; });
      var todayMin = todays.reduce(function(a, s) { return a + liveMinutes(s); }, 0);
      var sch = staffScheduleOn(me, today);
      var multiBranch = getActiveBranches().length > 1;
      var schLine = !sch ? '' : '<div class="shift-sched">' +
        '<span><i data-lucide="calendar-clock"></i>' + (sch.working ? 'Jadwal hari ini ' + escapeHtml(sch.start) + ' &ndash; ' + escapeHtml(sch.end) : escapeHtml(sch.off || 'Libur') + ' hari ini') + '</span>' +
        (sch.working && multiBranch ? '<span><i data-lucide="map-pin"></i>' + escapeHtml(sch.branch ? getBranchName(sch.branch) : 'Semua cabang') + '</span>' : '') +
        (todays.length && shiftLateMin(todays[0], sch) ? '<span class="late"><i data-lucide="alert-circle"></i>Terlambat ' + lateText(shiftLateMin(todays[0], sch)) + '</span>' : '') +
      '</div>';
      var mismatch = open && multiBranch && sch && sch.working && sch.branch && open.branch_id && open.branch_id !== sch.branch
        ? '<div class="shift-mismatch"><i data-lucide="alert-triangle" style="width:15px;height:15px;flex-shrink:0;margin-top:1px;"></i><span>Shift ini dibuka di <b>' + escapeHtml(getBranchName(open.branch_id)) +
          '</b>, sedangkan jadwal hari ini di <b>' + escapeHtml(getBranchName(sch.branch)) + '</b>. Tutup shift lalu buka lagi agar tercatat di cabang sesuai jadwal.</span></div>'
        : '';
      if (open) {
        return '<div class="shift-card on">' +
          '<div class="shift-ic"><i data-lucide="clock"></i></div>' +
          '<div class="shift-tx"><b>Sedang bertugas</b><span>Buka shift ' + wibTime(open.opened_at) + ' WIB &middot; ' + durText(liveMinutes(open)) + (open.opening_cash != null ? ' &middot; modal ' + formatRupiah(open.opening_cash) : '') + '</span></div>' +
          '<button type="button" class="btn btn-sm shift-btn-close" onclick="doShift(\'close\')"><i data-lucide="log-out" style="width:14px;height:14px;"></i> Tutup Shift</button>' +
        '</div>' + schLine + mismatch;
      }
      return '<div class="shift-card' + (todays.length ? ' done' : ' off') + '">' +
        '<div class="shift-ic"><i data-lucide="' + (todays.length ? 'check-circle' : 'alarm-clock') + '"></i></div>' +
        '<div class="shift-tx"><b>' + (todays.length ? 'Shift hari ini selesai' : 'Belum buka shift') + '</b><span>' +
          (todays.length ? 'Total ' + durText(todayMin) + ' hari ini' : 'Wajib buka shift & isi modal laci kas sebelum melayani') + '</span></div>' +
        '<button type="button" class="btn btn-primary btn-sm" onclick="doShift(\'open\')"><i data-lucide="log-in" style="width:14px;height:14px;"></i> Buka Shift</button>' +
      '</div>' + schLine;
    }

    function setShiftDate(v) { APP_STATE.shiftDate = v || ''; renderActivePage(); }

    // Jadwal staf pada tanggal (YYYY-MM-DD): slot khusus > jadwal mingguan > jam buka toko.
    // null = tidak memakai jadwal (kasir).
    function staffScheduleOn(b, dateStr) {
      if (!b || (b.staff_role || 'barber') === 'cashier') return null;
      var D = APP_STATE.data, st = D.settings || {};
      var day = String(dateStr).slice(0, 10);
      var res = { working: true, start: st.booking_open_time || '09:00', end: st.booking_close_time || '21:00', branch: barberBranchOn(b.id, day), off: '' };
      var slot = (D.barberSlotDays || []).find(function(x) { return x.barber_id === b.id && String(x.slot_date).slice(0, 10) === day; });
      var wd = new Date(day + 'T00:00:00Z').getUTCDay();
      var sc = (D.barberSchedules || []).find(function(x) { return x.barber_id === b.id && Number(x.weekday) === wd; });
      if (slot) { res.start = slot.start_time; res.end = slot.end_time; }
      else if (sc) { res.working = !!sc.is_working; res.start = sc.start_time; res.end = sc.end_time; if (!sc.is_working) res.off = 'Libur mingguan'; }
      var to = (D.barberTimeOff || []).find(function(t) { return t.barber_id === b.id && String(t.off_date).slice(0, 10) === day && (!t.start_time || !t.end_time); });
      if (to) { res.working = false; res.off = to.reason ? 'Libur: ' + to.reason : 'Libur'; }
      return res;
    }
    function hmToMin(t) { var m = /^(\d{1,2}):(\d{2})/.exec(String(t || '')); return m ? Number(m[1]) * 60 + Number(m[2]) : null; }
    // keterlambatan buka shift pertama dibanding jam mulai jadwal (toleransi 10 menit)
    function shiftLateMin(firstShift, sch) {
      if (!firstShift || !sch || !sch.working) return 0;
      var a = hmToMin(wibTime(firstShift.opened_at)), b = hmToMin(sch.start);
      if (a == null || b == null) return 0;
      return a - b > 10 ? a - b : 0;
    }
    function lateText(m) { return m >= 60 ? Math.floor(m / 60) + ' j ' + (m % 60) + ' mnt' : m + ' mnt'; }

    function shiftRowHtml(s, canManage) {
      var me = APP_STATE.currentUser || {};
      var flags = (s.forgot_close ? '<span class="badge badge-red">Lupa tutup</span>' : '') + (s.edited ? '<span class="badge badge-gray">Dikoreksi</span>' : '');
      var locs = mapLink(s.open_lat, s.open_lng, 'Lokasi buka') + mapLink(s.close_lat, s.close_lng, 'Lokasi tutup');
      var cash = '';
      if (s.opening_cash != null) cash += '<span class="badge badge-gray">Modal ' + formatRupiah(s.opening_cash) + '</span>';
      if (s.closing_cash != null) {
        var d = Number(s.cash_diff || 0);
        cash += '<span class="badge badge-gray">Laci ' + formatRupiah(s.closing_cash) + '</span>' +
          '<span class="badge ' + (d === 0 ? 'badge-green' : 'badge-red') + '">' + shiftDiffLabel(d) + '</span>';
      }
      var canReport = s.closed_at || canManage;
      return '<div class="shift-row">' +
        '<div class="shift-times"><b>' + wibTime(s.opened_at) + ' &ndash; ' + (s.closed_at ? wibTime(s.closed_at) : '<span style="color:var(--primary);">bertugas</span>') + '</b>' +
          '<span>' + durText(liveMinutes(s)) + (liveMinutes(s) >= 480 ? ' &middot; ≥ 8 jam' : '') + '</span></div>' +
        '<div class="shift-meta">' + flags + cash + locs + '</div>' +
        '<div class="shift-acts">' +
          (canReport ? '<button type="button" class="btn btn-soft btn-sm" onclick="openShiftReport(\'' + s.id + '\')">Laporan</button>' : '') +
        (canManage ? 
          '<button type="button" class="btn btn-secondary btn-sm" onclick="openShiftEdit(\'' + s.id + '\')">Koreksi</button>' +
          (me.role === 'owner' ? '<button type="button" class="btn btn-danger btn-sm" style="width:32px;padding:0;" onclick="deleteShift(\'' + s.id + '\')"><i data-lucide="trash-2" style="width:14px;height:14px;"></i></button>' : '') : '') +
        '</div>' +
      '</div>';
    }

    function renderShiftsPage() {
      var me = APP_STATE.currentUser || {};
      var canManage = me.role === 'owner' || me.role === 'manager';
      var today = APP_STATE.data.serverDate || '';
      var day = APP_STATE.shiftDate || today;
      var html = '';

      var mine = myShiftCardHtml();
      if (mine) html += '<div class="sec-head"><h3>Shift Saya</h3></div>' + mine;

      if (canManage) {
        var f = activeBranchFilter();
        // cabang tiap staf pada hari itu: cabang shift-nya, atau cabang di jadwal kerja hari itu
        var dayBranch = function(b) {
          var sh = shiftsOf(b.id).filter(function(s) { return String(s.shift_date) === day && s.branch_id; }).pop();
          return sh ? sh.branch_id : barberBranchOn(b.id, day);
        };
        var staff = (APP_STATE.data.barbers || []).filter(function(b) { var br = dayBranch(b); return !f || !br || br === f; });
        var onDuty = 0, done = 0, absent = 0, offCnt = 0;
        var multiBranch = getActiveBranches().length > 1;
        var cards = staff.map(function(b) {
          var ss = shiftsOf(b.id).filter(function(s) { return String(s.shift_date) === day; });
          var open = ss.filter(function(s) { return !s.closed_at; }).pop();
          var total = ss.reduce(function(a, s) { return a + liveMinutes(s); }, 0);
          var sch = staffScheduleOn(b, day);
          var isOff = !ss.length && sch && !sch.working;
          var st, rank;
          if (open) { st = '<span class="badge badge-green">Bertugas</span>'; onDuty++; rank = 0; }
          else if (ss.length) { st = '<span class="badge badge-blue">Sudah pulang</span>'; done++; rank = 2; }
          else if (isOff) { st = '<span class="badge badge-gray">Libur</span>'; offCnt++; rank = 3; }
          else { st = '<span class="badge badge-amber">' + (day === today ? 'Belum datang' : 'Tidak masuk') + '</span>'; absent++; rank = 1; }
          var late = shiftLateMin(ss[0], sch);
          var info = [];
          if (sch) info.push('<span><i data-lucide="calendar-clock"></i>' + (sch.working ? escapeHtml(sch.start) + ' &ndash; ' + escapeHtml(sch.end) : escapeHtml(sch.off || 'Libur')) + '</span>');
          else info.push('<span><i data-lucide="user"></i>Kasir</span>');
          if (multiBranch) info.push('<span><i data-lucide="map-pin"></i>' + escapeHtml(dayBranch(b) ? getBranchName(dayBranch(b)) : 'Semua cabang') + '</span>');
          if (ss.length) info.push('<span><i data-lucide="timer"></i>' + durText(total) + '</span>');
          if (late) info.push('<span class="late"><i data-lucide="alert-circle"></i>Terlambat ' + lateText(late) + '</span>');
          var btn = day !== today ? '' : (open
            ? '<button type="button" class="btn btn-secondary btn-sm" onclick="doShift(\'close\', \'' + b.id + '\')">Tutup shift</button>'
            : '<button type="button" class="btn btn-soft btn-sm" onclick="doShift(\'open\', \'' + b.id + '\')">Buka shift</button>');
          return { rank: rank, name: String(b.name || ''), html: '<div class="card shift-staff' + (isOff ? ' is-off' : '') + '">' +
            '<div class="shift-staff-top"><span class="cs-av">' + escapeHtml(String(b.name || '?').charAt(0).toUpperCase()) + '</span>' +
              '<div style="flex:1;min-width:0;"><div class="pr-name">' + escapeHtml(b.name) + '</div>' +
              '<div class="shift-info">' + info.join('') + '</div></div>' +
              st + '</div>' +
            (ss.length ? ss.map(function(s) { return shiftRowHtml(s, true); }).join('') : '') +
            (btn ? '<div class="shift-acts" style="margin-top:8px;">' + btn + '</div>' : '') +
          '</div>' };
        });
        // urutan: bertugas, belum datang, sudah pulang, libur
        cards.sort(function(a, b) { return a.rank - b.rank || a.name.localeCompare(b.name); });
        var rows = cards.map(function(c) { return c.html; }).join('');

        html +=
          '<div class="card" style="margin:16px 0;">' +
            '<div class="pr-head"><div><div class="pr-eyebrow">Papan shift</div><div class="pr-month">' + escapeHtml(shortDate(day)) + (day === today ? ' (hari ini)' : '') + '</div></div>' +
              '<input type="date" class="form-control" style="width:auto;min-height:42px;" value="' + day + '" max="' + today + '" onchange="setShiftDate(this.value)"></div>' +
            '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:10px;">Semua staf wajib buka shift (dengan modal laci kas) sebelum melayani atau menerima pembayaran, dan tutup shift (hitung uang laci) saat pulang.</div>' +
          '</div>' +
          '<div class="kpi-grid shift-kpi">' +
            '<div class="card kpi-card dark"><div class="kpi-label">Bertugas</div><div class="kpi-val">' + onDuty + '</div></div>' +
            '<div class="card kpi-card"><div class="kpi-label">' + (day === today ? 'Belum datang' : 'Tidak masuk') + '</div><div class="kpi-val">' + absent + '</div></div>' +
            '<div class="card kpi-card"><div class="kpi-label">Sudah pulang</div><div class="kpi-val">' + done + '</div></div>' +
            '<div class="card kpi-card"><div class="kpi-label">Libur</div><div class="kpi-val">' + offCnt + '</div></div>' +
          '</div>' +
          '<div class="pr-grid">' + (rows || '<div class="card">Belum ada data staf.</div>') + '</div>';
      }

      var myRow = getMyStaffRow();
      if (myRow && !canManage) {
        var month = today.slice(0, 7);
        var mineList = shiftsOf(myRow.id).filter(function(s) { return String(s.shift_date).slice(0, 7) === month; }).slice().reverse();
        var perDay = {};
        mineList.forEach(function(s) { perDay[s.shift_date] = (perDay[s.shift_date] || 0) + liveMinutes(s); });
        var days = Object.keys(perDay).length, full = Object.keys(perDay).filter(function(k) { return perDay[k] >= 480; }).length;
        var mins = Object.keys(perDay).reduce(function(a, k) { return a + perDay[k]; }, 0);
        html += '<div class="kpi-grid shift-kpi3" style="margin-top:16px;">' +
            '<div class="card kpi-card dark"><div class="kpi-label">Hari kerja ' + escapeHtml(payrollMonthLabel(month)) + '</div><div class="kpi-val">' + days + '</div></div>' +
            '<div class="card kpi-card"><div class="kpi-label">Hari ≥ 8 jam</div><div class="kpi-val">' + full + '</div></div>' +
            '<div class="card kpi-card"><div class="kpi-label">Total jam</div><div class="kpi-val">' + durText(mins) + '</div></div>' +
          '</div>' +
          '<div class="card" style="padding:8px 16px;"><h3 style="font-size:1rem;font-weight:800;margin:8px 0;">Riwayat Shift Bulan Ini</h3>' +
          (mineList.length ? mineList.map(function(s) { return '<div style="font-size:0.74rem;color:var(--text-muted);margin-top:8px;">' + escapeHtml(shortDate(s.shift_date)) + '</div>' + shiftRowHtml(s, false); }).join('')
            : '<div style="text-align:center;color:var(--text-muted);padding:18px;">Belum ada shift bulan ini.</div>') +
          '</div>';
      }

      if (!html) html = '<div class="card">Akun Anda belum terhubung ke data barber/staf. Hubungi Owner.</div>';
      document.getElementById('mainContent').innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    function openShiftEdit(id) {
      var s = (APP_STATE.data.barberShifts || []).find(function(x) { return x.id === id; });
      if (!s) return;
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">Koreksi Jam Shift</h3>' +
        '<div style="font-size:0.84rem;color:var(--text-muted);margin-bottom:14px;">' + escapeHtml(getBarberName(s.barber_id)) + ' &middot; ' + escapeHtml(shortDate(s.shift_date)) + '</div>' +
        '<form onsubmit="submitShiftEdit(event, \'' + s.id + '\')">' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Jam buka</label><input type="time" id="shOpen" class="form-control" value="' + wibTime(s.opened_at) + '" required></div>' +
            '<div class="form-group"><label class="form-label">Jam tutup</label><input type="time" id="shClose" class="form-control" value="' + (s.closed_at && !s.forgot_close ? wibTime(s.closed_at) : '') + '"></div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">Alasan koreksi (wajib)</label><input type="text" id="shNote" class="form-control" maxlength="200" placeholder="Contoh: lupa tutup shift, pulang 21:00" required></div>' +
          '<div style="font-size:0.74rem;color:var(--text-muted);margin-bottom:12px;">Kosongkan jam tutup jika barber masih bertugas.</div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;"><button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn btn-primary">Simpan</button></div>' +
        '</form>';
      openModal(html);
    }

    function submitShiftEdit(event, id) {
      event.preventDefault();
      var payload = { id: id, open_time: document.getElementById('shOpen').value, close_time: document.getElementById('shClose').value, note: document.getElementById('shNote').value.trim() };
      if (!payload.note) { showToast('warning', 'Alasan koreksi wajib diisi.'); return; }
      closeModal();
      showLoading('Menyimpan koreksi...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); APP_STATE.payrollCache = null; refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .shiftUpdate(APP_STATE.authToken, payload);
    }

    function deleteShift(id) {
      var go = function() {
        showLoading('Menghapus...');
        google.script.run
          .withSuccessHandler(function(r) { showToast('success', r.message); APP_STATE.payrollCache = null; refreshAllData(false); })
          .withFailureHandler(handleServerError)
          .shiftDelete(APP_STATE.authToken, id);
      };
      if (typeof Swal !== 'undefined' && Swal.fire) {
        Swal.fire({ title: 'Hapus data shift?', icon: 'warning', showCancelButton: true, confirmButtonText: 'Ya, hapus', cancelButtonText: 'Batal' })
          .then(function(x) { if (x && x.isConfirmed) go(); });
      } else if (confirm('Hapus data shift?')) go();
    }

    function payrollShiftHtml(r) {
      var month = r.month, cur = (APP_STATE.data.serverDate || '').slice(0, 7);
      var p = month.split('-');
      var dim = new Date(Number(p[0]), Number(p[1]), 0).getDate();
      var elapsed = month === cur ? Number((APP_STATE.data.serverDate || '').slice(8, 10)) : (month < cur ? dim : 0);
      var multi = Number(r.branch_count || 1) > 1;
      var off = Math.max(0, elapsed - Number((multi ? r.shift_days_all : r.shift_days) || 0));
      return '<div class="pr-shift">' +
        '<i data-lucide="clock" style="width:14px;height:14px;"></i>' +
        '<span><b>' + Number(r.shift_days || 0) + '</b> hari kerja' + (multi ? ' di cabang ini (total ' + Number(r.shift_days_all || 0) + ' hari semua cabang)' : '') + ' &middot; <b>' + Number(r.shift_full_days || 0) + '</b> hari ≥ 8 jam &middot; ' + durText(r.shift_minutes) +
        ' &middot; tidak masuk <b' + (off > 4 ? ' style="color:var(--danger);"' : '') + '>' + off + '</b> dari ' + elapsed + ' hari' +
        (Number(r.shift_forgot) > 0 ? ' &middot; <span style="color:var(--danger);">' + r.shift_forgot + 'x lupa tutup</span>' : '') + '</span></div>';
    }

    /* =========================================================================
       FILTER CABANG (laporan, transaksi, komisi/gaji, pengeluaran)
       ========================================================================= */
    function getActiveBranches() {
      return (APP_STATE.data.branches || []).filter(function(b) { return b.is_active !== false; });
    }
    function getBranchName(id) {
      if (!id) return 'Pusat / Umum';
      var b = (APP_STATE.data.branches || []).find(function(x) { return x.id === id; });
      return b ? b.name : 'Cabang dihapus';
    }
    // cabang tempat bertugas hari ini (shift terbuka -> jadwal hari ini -> cabang utama)
    function getMyBranchId() {
      return (APP_STATE.currentUser && APP_STATE.currentUser.branchId) || '';
    }
    // cabang utama staf (untuk gaji & bon)
    function getHomeBranchId() {
      var u = APP_STATE.currentUser;
      if (!u) return '';
      return (u.homeBranchId !== undefined ? u.homeBranchId : u.branchId) || '';
    }
    function homeBranchFilter() {
      return getHomeBranchId() || APP_STATE.branchFilter || '';
    }
    // perbarui cabang tugas dari server; true bila berubah
    function syncMyBranch(r) {
      var u = APP_STATE.currentUser;
      if (!u || !r || r.myBranchId === undefined) return false;
      if (r.homeBranchId !== undefined) u.homeBranchId = r.homeBranchId || '';
      if (r.mainBranchId !== undefined) u.mainBranchId = r.mainBranchId || '';
      var next = r.myBranchId || '';
      if ((u.branchId || '') === next) return false;
      u.branchId = next;
      return true;
    }
    // jabatan yang berlaku hari ini dari server (peran per cabang); true bila berubah
    function syncMyRole(r) {
      var u = APP_STATE.currentUser;
      if (!u || !r || !r.myRole) return false;
      u.baseRole = r.baseRole || r.myRole;
      if (u.role === r.myRole) return false;
      u.role = r.myRole;
      paintRoleLabel();
      return true;
    }
    // peran per cabang seorang staf: { branch_id: role }
    function staffBranchRolesOf(barberId) {
      var m = {};
      (APP_STATE.data.staffBranchRoles || []).forEach(function(x) { if (x.barber_id === barberId) m[x.branch_id] = x.role; });
      return m;
    }
    function activeBranchFilter() {
      return getMyBranchId() || APP_STATE.branchFilter || '';
    }
    function inBranch(row) {
      if (APP_STATE.currentUser && APP_STATE.currentUser.role === 'barber') return true;
      var f = activeBranchFilter();
      return !f || (row && row.branch_id === f);
    }
    // booking/antrean: tampil di cabang tempat barber bertugas pada tanggal itu;
    // booking tanpa cabang tampil di semua cabang; barber selalu melihat booking miliknya.
    function aptInBranch(a) {
      var f = activeBranchFilter();
      if (!f || !a.branch_id || a.branch_id === f) return true;
      var mine = getMyStaffRow();
      return !!mine && String(a.barber_id) === String(mine.id);
    }
    function aptBranchHtml(a) {
      if (getActiveBranches().length < 2 || !a.branch_id) return '';
      return '<div style="font-size:0.72rem;color:var(--text-muted);margin-top:2px;"><i data-lucide="map-pin" style="width:11px;height:11px;vertical-align:-1px;"></i> ' + escapeHtml(getBranchName(a.branch_id)) + '</div>';
    }
    // cabang tempat barber bertugas pada tanggal (YYYY-MM-DD) menurut jadwal mingguan
    function barberBranchOn(barberId, dateStr) {
      var b = findBarberAny(barberId);
      var wd = new Date(String(dateStr).slice(0, 10) + 'T00:00:00Z').getUTCDay();
      var s = (APP_STATE.data.barberSchedules || []).find(function(x) { return x.barber_id === barberId && Number(x.weekday) === wd; });
      return (s && s.branch_id) || (b && b.branch_id) || '';
    }
    /* Stok per cabang. data.productStocks belum ada bila database belum dimigrasi: pakai satu angka toko. */
    function isUnlimitedProduct(p) { return p.is_unlimited === true || Number(p.stock) >= 999999; }
    function productStock(p, branchId) {
      if (isUnlimitedProduct(p)) return 999999;
      var rows = APP_STATE.data.productStocks;
      if (!rows || !branchId) return Number(p.stock);
      var row = rows.find(function(x) { return x.product_id === p.id && x.branch_id === branchId; });
      return row ? Number(row.stock) : 0;
    }
    function isMultiStock() { return !!APP_STATE.data.productStocks && getActiveBranches().length > 1; }
    function isLowStock(p, branchId) { return !isUnlimitedProduct(p) && productStock(p, branchId) <= Number(p.min_stock); }
    // tanpa filter cabang: menipis di salah satu cabang aktif
    function isLowStockAnywhere(p) {
      var f = activeBranchFilter();
      if (f || !isMultiStock()) return isLowStock(p, f);
      return getActiveBranches().some(function(b) { return isLowStock(p, b.id); });
    }
    // cabang yang stoknya boleh diubah pengguna ini
    function editableStockBranches() {
      if (!APP_STATE.data.productStocks) return [];
      if ((APP_STATE.currentUser || {}).role === 'owner') return getActiveBranches();
      var mine = getMyBranchId();
      return getActiveBranches().filter(function(b) { return mine ? b.id === mine : getActiveBranches().length === 1; });
    }
    function setBranchFilter(v) {
      APP_STATE.branchFilter = v || '';
      renderActivePage();
    }
    function branchOptionsHtml(selected, withAll, allLabel) {
      var h = withAll ? '<option value="">' + escapeHtml(allLabel || 'Semua Cabang') + '</option>' : '';
      getActiveBranches().forEach(function(b) {
        h += '<option value="' + b.id + '"' + (b.id === selected ? ' selected' : '') + '>' + escapeHtml(b.name) + '</option>';
      });
      return h;
    }
    function branchBarHtml() {
      var mine = getMyBranchId();
      var list = getActiveBranches();
      if (mine) {
        var cu = APP_STATE.currentUser;
        var home = cu.mainBranchId !== undefined ? cu.mainBranchId : getHomeBranchId();
        var away = home && home !== mine;
        return '<div id="branchBar" class="card" style="margin-bottom:12px;padding:10px 14px;display:flex;flex-wrap:wrap;align-items:center;gap:4px 8px;font-size:0.85rem;"><i data-lucide="map-pin" style="width:16px;height:16px;"></i> ' +
          (away ? 'Bertugas hari ini di' : 'Cabang Anda:') + ' <strong>' + escapeHtml(getBranchName(mine)) + '</strong>' +
          (cu.baseRole && cu.baseRole !== cu.role ? '<span class="badge badge-blue">sebagai ' + escapeHtml(staffRoleLabel(cu.role)) + '</span>' : '') +
          (away ? '<span style="font-size:0.75rem;color:var(--text-muted);">(cabang utama: ' + escapeHtml(getBranchName(home)) + ')</span>' : '') +
        '</div>';
      }
      if (!list.length) return '';
      if (APP_STATE.currentUser && APP_STATE.currentUser.role !== 'owner') {
        return '<div id="branchBar" class="card" style="margin-bottom:12px;padding:10px 14px;display:flex;align-items:center;gap:8px;font-size:0.85rem;color:var(--danger);"><i data-lucide="map-pin" style="width:16px;height:16px;"></i> Akun Anda belum ditugaskan ke cabang. Hubungi Owner untuk mengatur penugasan cabang.</div>';
      }
      return '<div id="branchBar" class="card" style="margin-bottom:12px;padding:10px 14px;display:flex;flex-wrap:wrap;align-items:center;gap:10px;">' +
        '<span style="display:flex;align-items:center;gap:6px;font-size:0.85rem;font-weight:700;"><i data-lucide="map-pin" style="width:16px;height:16px;"></i> Cabang</span>' +
        '<select class="form-control" style="width:auto;min-width:200px;min-height:36px;" onchange="setBranchFilter(this.value)">' + branchOptionsHtml(APP_STATE.branchFilter, true) + '</select>' +
        '<span style="font-size:0.78rem;color:var(--text-muted);">' + (APP_STATE.branchFilter ? 'Data difilter untuk cabang ini.' : 'Menampilkan gabungan semua cabang.') + '</span>' +
      '</div>';
    }
    function withBranchBar(fn) {
      return function() {
        fn.apply(this, arguments);
        var host = document.getElementById('mainContent');
        if (!host) return;
        var old = document.getElementById('branchBar');
        if (old) old.remove();
        var h = branchBarHtml();
        if (h) { host.insertAdjacentHTML('afterbegin', h); if (typeof lucide !== 'undefined') lucide.createIcons(); }
      };
    }
    function branchSelectField(id, selected, label) {
      var mine = getMyBranchId();
      if (mine) return '';
      var list = getActiveBranches();
      if (!list.length) return '';
      return '<div class="form-group"><label class="form-label">' + (label || 'Cabang') + '</label><select id="' + id + '" class="form-control">' + branchOptionsHtml(selected, true, 'Pusat / Umum (semua cabang)') + '</select></div>';
    }

    /* Jadwal libur karyawan (tampil di dashboard semua user) */
    function dashboardTimeOffHtml() {
      var d = APP_STATE.data;
      var me = APP_STATE.currentUser || {};
      var showReason = me.role === 'owner' || me.role === 'manager';
      var today = String(d.serverDate).slice(0, 10);
      var dayMs = 86400000;
      var toUtc = function(s) { return Date.parse(s + 'T00:00:00Z'); };
      var isoOf = function(ms) { return new Date(ms).toISOString().slice(0, 10); };
      var dm = function(s) { var p = s.split('-'); return Number(p[2]) + ' ' + ID_MONTHS[Number(p[1]) - 1]; };
      var range = function(a, b) {
        if (a === b) return dm(a);
        return a.slice(0, 7) === b.slice(0, 7) ? Number(a.slice(8)) + '&ndash;' + dm(b) : dm(a) + ' &ndash; ' + dm(b);
      };
      var staff = (d.barbers || []).slice().sort(function(a, b) { return String(a.name).localeCompare(String(b.name)); });
      var timeOff = (d.barberTimeOff || []).filter(function(t) { return String(t.off_date).slice(0, 10) >= today; });
      var weeklyOff = (d.barberSchedules || []).filter(function(s) { return s.is_working === false || s.is_working === 'false'; });
      var hasSlot = function(bid, day) {
        return (d.barberSlotDays || []).some(function(x) { return x.barber_id === bid && String(x.slot_date).slice(0, 10) === day; });
      };
      var offOn = function(b, day) { // '' = tidak libur, 'Seharian' atau 'HH:MM-HH:MM'
        var parts = timeOff.filter(function(t) { return t.barber_id === b.id && String(t.off_date).slice(0, 10) === day; });
        if (parts.some(function(t) { return !t.start_time || !t.end_time; })) return 'Seharian';
        var wd = new Date(toUtc(day)).getUTCDay();
        if (!hasSlot(b.id, day) && weeklyOff.some(function(s) { return s.barber_id === b.id && Number(s.weekday) === wd; })) return 'Seharian';
        return parts.map(function(t) { return t.start_time + '&ndash;' + t.end_time; }).join(', ');
      };
      var whoOff = function(day) {
        return staff.map(function(b) { var o = offOn(b, day); return o ? escapeHtml(b.name) + (o === 'Seharian' ? '' : ' (' + o + ')') : ''; })
          .filter(Boolean);
      };
      var tomorrow = isoOf(toUtc(today) + dayMs);
      var offToday = whoOff(today), offTomorrow = whoOff(tomorrow);

      var rows = staff.map(function(b) {
        var chips = [];
        var mine = timeOff.filter(function(t) { return t.barber_id === b.id; })
          .sort(function(x, y) { return String(x.off_date).localeCompare(String(y.off_date)); });
        // gabungkan tanggal libur seharian yang berurutan
        var full = mine.filter(function(t) { return !t.start_time || !t.end_time; });
        var i = 0;
        while (i < full.length) {
          var a = String(full[i].off_date).slice(0, 10), e = a, why = [full[i].reason];
          while (i + 1 < full.length && toUtc(String(full[i + 1].off_date).slice(0, 10)) - toUtc(e) <= dayMs) {
            i++; e = String(full[i].off_date).slice(0, 10); why.push(full[i].reason);
          }
          var r = why.filter(function(x, k) { return x && why.indexOf(x) === k; }).join(', ');
          chips.push({ k: a, h: '<span class="off-chip"><i data-lucide="calendar-x"></i>' + range(a, e) + (showReason && r ? ' &middot; ' + escapeHtml(r) : '') + '</span>' });
          i++;
        }
        mine.filter(function(t) { return t.start_time && t.end_time; }).forEach(function(t) {
          chips.push({ k: String(t.off_date).slice(0, 10) + ' ' + t.start_time, h: '<span class="off-chip part"><i data-lucide="clock"></i>' + dm(String(t.off_date).slice(0, 10)) + ', ' + escapeHtml(t.start_time) + '&ndash;' + escapeHtml(t.end_time) +
            (showReason && t.reason ? ' &middot; ' + escapeHtml(t.reason) : '') + '</span>' });
        });
        var weekly = SCH_DAY_ORDER.filter(function(wd) { return weeklyOff.some(function(s) { return s.barber_id === b.id && Number(s.weekday) === wd; }); });
        chips.sort(function(x, y) { return x.k < y.k ? -1 : (x.k > y.k ? 1 : 0); });
        chips = chips.map(function(c) { return c.h; });
        if (weekly.length) chips.push('<span class="off-chip weekly"><i data-lucide="repeat"></i>Libur rutin: ' + weekly.map(function(wd) { return SCH_DAY_NAMES[wd]; }).join(', ') + '</span>');
        if (!chips.length) return '';
        return '<div class="schv-row"><div class="schv-day">' + escapeHtml(b.name) + '</div><div class="off-chips">' + chips.join('') + '</div></div>';
      }).join('');

      var line = function(label, list) {
        return '<div class="off-now"><b>' + label + '</b>' + (list.length ? list.join(', ') : '<span style="color:var(--text-muted);">Semua masuk</span>') + '</div>';
      };
      return '<div class="card" style="margin-bottom:16px;">' +
        '<div style="display:flex;justify-content:space-between;align-items:center;gap:10px;margin-bottom:10px;">' +
          '<h3 style="font-size:1rem;font-weight:800;">Jadwal Libur</h3>' +
          (hasModule('schedule') ? '<button type="button" class="btn btn-soft btn-sm" onclick="navigateTo(\'schedule\')">Jadwal Kerja</button>' : '') +
        '</div>' +
        '<div class="off-now-wrap">' + line('Hari ini', offToday) + line('Besok', offTomorrow) + '</div>' +
        (rows ? '<div class="schv-list">' + rows + '</div>'
              : '<div style="color:var(--text-muted);font-size:0.85rem;padding:6px 0;">Tidak ada jadwal libur.</div>') +
      '</div>';
    }

    function renderDashboard() {
      var role = APP_STATE.currentUser.role;
      var isOwner = role === 'owner';
      var today = APP_STATE.data.serverDate;

      var paidToday = APP_STATE.data.transactions.filter(function(t) {
        return t.status === 'paid' && String(t.created_at).indexOf(today) === 0 && inBranch(t);
      });

      var omzetToday = paidToday.reduce(function(sum, t) { return sum + Number(t.total || 0); }, 0);
      var trxCountToday = paidToday.length;

      var todayTrxIds = paidToday.map(function(t) { return t.id; });
      var todayItems = APP_STATE.data.transactionItems.filter(function(it) {
        return todayTrxIds.indexOf(it.transaction_id) !== -1;
      });
      var commToday = todayItems.reduce(function(sum, it) { return sum + Number(it.commission_amount || 0); }, 0);
      var expToday = APP_STATE.data.expenses
        .filter(function(e) { return String(e.expense_date) === today && inBranch(e); })
        .reduce(function(sum, e) { return sum + Number(e.amount || 0); }, 0);
      var netProfitToday = omzetToday - commToday - expToday;

      var activeQueue = APP_STATE.data.appointments.filter(function(a) {
        return String(a.appointment_date) === today && ['waiting', 'in_progress', 'confirmed'].indexOf(a.status) !== -1;
      });

      var lowStockProducts = APP_STATE.data.products.filter(isLowStockAnywhere);

      var kpiHtml =
        '<div class="card kpi-card dark' + (isOwner ? ' kpi-dup' : '') + '">' +
          '<div class="kpi-top"><span class="kpi-ic"><i data-lucide="trending-up"></i></span></div>' +
          '<div class="kpi-label">' + 'Omzet hari ini' + '</div>' +
          '<div class="kpi-val">' + formatRupiah(omzetToday) + '</div>' +
          '<div class="kpi-sub">' + 'Dari ' + trxCountToday + ' transaksi selesai' + '</div>' +
        '</div>' +
        '<div class="card kpi-card">' +
          '<div class="kpi-top"><span class="kpi-ic"><i data-lucide="clock"></i></span></div>' +
          '<div class="kpi-label">' + 'Antrean & booking aktif' + '</div>' +
          '<div class="kpi-val">' + activeQueue.length + ' pelanggan' + '</div>' +
          '<div class="kpi-sub">' + 'Menunggu & sedang dilayani' + '</div>' +
        '</div>' +
        '<div class="card kpi-card' + (isOwner ? '' : ' kpi-dup') + '">' +
          '<div class="kpi-top"><span class="kpi-ic"><i data-lucide="wallet"></i></span></div>' +
          '<div class="kpi-label">' + (isOwner ? 'Estimasi laba bersih' : 'Total komisi hari ini') + '</div>' +
          '<div class="kpi-val">' + formatRupiah(isOwner ? netProfitToday : commToday) + '</div>' +
          '<div class="kpi-sub">' + (isOwner ? 'Omzet - komisi - pengeluaran' : 'Komisi layanan & produk') + '</div>' +
        '</div>' +
        '<div class="card kpi-card">' +
          '<div class="kpi-top"><span class="kpi-ic"><i data-lucide="package"></i></span></div>' +
          '<div class="kpi-label">' + 'Peringatan stok produk' + '</div>' +
          '<div class="kpi-val">' + (lowStockProducts.length > 0 ? lowStockProducts.length + ' perlu restock' : 'Stok aman') + '</div>' +
          '<div class="kpi-sub">' + 'Produk di bawah batas minimum' + '</div>' +
        '</div>';

      var queueRows = activeQueue.slice(0, 6).map(function(a) {
        var badgeCls = a.status === 'in_progress' ? 'badge-blue' : (a.status === 'confirmed' ? 'badge-green' : 'badge-amber');
        return '<tr>' +
          '<td><strong>' + escapeHtml(a.queue_number) + '</strong></td>' +
          '<td>' + escapeHtml(getCustomerName(a.customer_id)) + '</td>' +
          '<td>' + escapeHtml(getBarberName(a.barber_id)) + '</td>' +
          '<td>' + escapeHtml(a.appointment_time) + '</td>' +
          '<td><span class="badge ' + badgeCls + '">' + escapeHtml(statusLabel(a.status)) + '</span></td>' +
        '</tr>';
      }).join('');

      if (!queueRows) {
        queueRows = '<tr><td colspan="5" style="text-align:center;color:var(--text-muted);padding:20px;">Belum ada antrean aktif hari ini.</td></tr>';
      }

      var me = APP_STATE.currentUser || {};
      var hourWib = Number(new Date().toLocaleTimeString('en-GB', { timeZone: 'Asia/Jakarta', hour: '2-digit', hour12: false }));
      var greet = hourWib < 11 ? 'Selamat pagi' : (hourWib < 15 ? 'Selamat siang' : (hourWib < 18 ? 'Selamat sore' : 'Selamat malam'));
      var firstName = String(me.name || '').split(' ')[0] || 'Kak';

      var soldCount = APP_STATE.data.serviceSold || {};
      if (!APP_STATE.data.serviceSold) APP_STATE.data.transactionItems.forEach(function(it) {
        if (it.item_type === 'service') soldCount[it.item_id] = (soldCount[it.item_id] || 0) + Number(it.qty || 1);
      });
      var popular = APP_STATE.data.services.filter(function(sv) { return sv.is_active; })
        .slice().sort(function(a, b) { return (soldCount[b.id] || 0) - (soldCount[a.id] || 0); }).slice(0, 8);
      var canPos = hasModule('pos');
      var popularHtml = popular.map(function(sv) {
        return '<button type="button" class="pop-card" onclick="' + (canPos ? 'quickAddService(\'' + sv.id + '\')' : '') + '">' +
          '<span class="fav"><i data-lucide="heart"></i></span>' +
          '<div class="thumb"><i data-lucide="scissors"></i></div>' +
          '<div class="nm">' + escapeHtml(sv.name) + '</div>' +
          '<div class="pr">' + formatRupiah(sv.price) + '</div>' +
        '</button>';
      }).join('');

      var pendingBk = pendingBookingCount();
      var todayBk = APP_STATE.data.appointments.filter(function(a) { return a.type === 'booking' && String(a.appointment_date) === today && a.status !== 'cancelled'; }).length;

      var heroHtml =
        '<div class="hero-card">' +
          '<div class="hero-text">' +
            '<div class="eyebrow">' + (isOwner ? 'Omzet hari ini' : 'Komisi hari ini') + '</div>' +
            '<div class="big">' + formatRupiah(isOwner ? omzetToday : commToday) + '</div>' +
            '<div class="sub">' + trxCountToday + ' transaksi selesai &middot; ' + activeQueue.length + ' antrean aktif</div>' +
            (canPos ? '<button type="button" class="hero-btn" onclick="navigateTo(\'pos\')">Buka Kasir <i data-lucide="arrow-right" style="width:15px;height:15px;"></i></button>' : '') +
          '</div>' +
          '<div class="hero-art"><i data-lucide="scissors"></i></div>' +
        '</div>';

      var searchHtml = hasModule('customers')
        ? '<div class="search-row">' +
            '<label class="search-box"><i data-lucide="search"></i><input type="search" placeholder="Cari pelanggan, lalu tekan Enter..." onkeydown="if(event.key===\'Enter\'){APP_STATE.customerSearch=this.value;navigateTo(\'customers\');}"></label>' +
            (hasModule('reports') ? '<button type="button" class="square-btn" title="Laporan" onclick="navigateTo(\'reports\')"><i data-lucide="sliders-horizontal" style="width:19px;height:19px;"></i></button>' : '') +
          '</div>'
        : '';

      var bookingStrip = hasModule('booking')
        ? '<div class="reward-strip">' +
            '<div class="ic"><i data-lucide="calendar-heart"></i></div>' +
            '<div class="tx"><b>Booking Online</b><span>' + todayBk + ' booking hari ini' + (pendingBk ? ' &middot; ' + pendingBk + ' menunggu konfirmasi' : '') + '</span></div>' +
            '<button type="button" class="btn btn-primary btn-sm" onclick="navigateTo(\'booking\')">Lihat Booking</button>' +
          '</div>'
        : '';

      var html =
        '<div class="hello-block">' +
          '<div class="hello-small">' + greet + ', ' + escapeHtml(firstName) + ' &#9986;</div>' +
          '<div class="hello-title">Siap melayani pelanggan<br>hari ini?</div>' +
        '</div>' +
        myShiftCardHtml() +
        searchHtml +
        '<div class="dash-top">' +
          '<div>' + heroHtml + '<div class="hero-dots"><i class="on"></i><i></i><i></i></div>' + bookingStrip + '</div>' +
          '<div>' +
            (popularHtml ? '<div class="sec-head"><h3>Layanan Populer</h3>' + (hasModule('services') ? '<button type="button" class="link" onclick="navigateTo(\'services\')">Lihat semua</button>' : '') + '</div><div class="hscroll">' + popularHtml + '</div>' : '') +
          '</div>' +
        '</div>' +
        '<div class="sec-head"><h3>Ringkasan Hari Ini</h3></div>' +
        '<div class="kpi-grid">' + kpiHtml + '</div>' +
        dashboardTimeOffHtml() +
        '<div class="grid-2 dash-bottom">' +
          '<div class="card">' +
            '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px;">' +
              '<h3 style="font-size:1rem;font-weight:800;">Tren Pendapatan 7 Hari Terakhir</h3>' +
              '<span class="badge badge-gray">7 hari</span>' +
            '</div>' +
            '<div class="dash-chart" style="height:240px;position:relative;"><canvas id="dashboardRevenueChart"></canvas></div>' +
          '</div>' +

          '<div class="card">' +
            '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px;">' +
              '<h3 style="font-size:1rem;font-weight:800;">Jadwal & Antrean Aktif Hari Ini</h3>' +
              '<button type="button" class="btn btn-soft btn-sm" onclick="navigateTo(\'queue\')">Kelola Antrean</button>' +
            '</div>' +
            '<div class="table-responsive">' +
              '<table class="data-table">' +
                '<thead><tr><th>No.</th><th>Pelanggan</th><th>Barber</th><th>Jam</th><th>Status</th></tr></thead>' +
                '<tbody>' + queueRows + '</tbody>' +
              '</table>' +
            '</div>' +
          '</div>' +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;

      var ctx = document.getElementById('dashboardRevenueChart');
      if (ctx && typeof Chart !== 'undefined') {
        var labels = [];
        var values = [];
        for (var d = 6; d >= 0; d--) {
          var dt = new Date();
          dt.setDate(dt.getDate() - d);
          var isoDay = dt.toISOString().slice(0, 10);
          labels.push(isoDay.slice(5));
          var sumDay = APP_STATE.data.transactions
            .filter(function(t) { return t.status === 'paid' && String(t.created_at).indexOf(isoDay) === 0 && inBranch(t); })
            .reduce(function(acc, t) { return acc + Number(t.total || 0); }, 0);
          values.push(sumDay);
        }

        APP_STATE.charts.dashRev = new Chart(ctx, {
          type: 'bar',
          data: {
            labels: labels,
            datasets: [{
              label: 'Omzet (Rp)',
              data: values,
              backgroundColor: '#1D4FCB',
              borderRadius: 6
            }]
          },
          options: {
            responsive: true,
            maintainAspectRatio: false,
            plugins: { legend: { display: false } },
            scales: {
              y: { beginAtZero: true }
            }
          }
        });
      }
    }

    /* =========================================================================
       2. MODUL KASIR (POS) TERINTEGRASI
       ========================================================================= */
    function renderPosPage() {
      var pos = APP_STATE.pos;
      var query = pos.searchQuery.toLowerCase();

      var serviceCards = [];
      if (pos.tabFilter === 'ALL' || pos.tabFilter === 'SERVICE') {
        APP_STATE.data.services.forEach(function(s) {
          if (!s.is_active) return;
          if (query && s.name.toLowerCase().indexOf(query) === -1 && s.category.toLowerCase().indexOf(query) === -1) return;
          serviceCards.push({
            type: 'service',
            id: s.id,
            name: s.name,
            category: s.category,
            price: Number(s.price),
            meta: s.duration_minutes + ' mnt'
          });
        });
      }

      var productCards = [];
      var stockBranch = posStockBranch();
      if (pos.tabFilter === 'ALL' || pos.tabFilter === 'PRODUCT') {
        APP_STATE.data.products.forEach(function(p) {
          if (!p.is_active) return;
          if (query && p.name.toLowerCase().indexOf(query) === -1 && String(p.sku).toLowerCase().indexOf(query) === -1) return;
          productCards.push({
            type: 'product',
            id: p.id,
            name: p.name,
            category: p.category,
            price: Number(p.sell_price),
            stock: productStock(p, stockBranch),
            unlimited: isUnlimitedProduct(p)
          });
        });
      }

      var allCatalog = serviceCards.concat(productCards);
      var catalogHtml = allCatalog.map(function(item) {
        var isOut = item.type === 'product' && item.stock <= 0;
        var chip = item.type === 'service' ? escapeHtml(item.meta) : (isOut ? 'Stok habis' : (item.unlimited ? 'Tersedia' : 'Stok ' + item.stock));
        return '<button type="button" class="pop-card pos-tile' + (isOut ? ' out' : '') + '" ' + (isOut ? 'disabled' : '') + ' onclick="addPosItem(\'' + item.type + '\', \'' + item.id + '\')">' +
          '<span class="fav" aria-hidden="true"><i data-lucide="plus"></i></span>' +
          '<div class="thumb"><span class="chip">' + chip + '</span><i data-lucide="' + (item.type === 'service' ? 'scissors' : 'package') + '"></i></div>' +
          '<div class="nm">' + escapeHtml(item.name) + '</div>' +
          '<div class="pr">' + formatRupiah(item.price) + '<span class="mt"> · ' + chip + '</span></div>' +
        '</button>';
      }).join('');

      if (!catalogHtml) {
        catalogHtml = '<div style="grid-column:1/-1;text-align:center;padding:28px;color:var(--text-muted);">Tidak ada layanan atau produk yang cocok dengan pencarian.</div>';
      }

      syncCartPrices();
      syncCartSellers();
      var calc = posCalc();
      var cartItemsHtml = pos.cart.map(function(c, index) {
        var lineGross = Number(c.unit_price) * Number(c.qty);
        var lineNet = lineGross - Number(c.discount || 0);

        var barberSelect = '';
        if (c.item_type === 'service') {
          if (!c.barber_id) {
            c.barber_id = getDefaultBarberId();
          }
          var opts = '<option value="">-- Pilih Barber Wajib --</option>' +
            posSellers().map(function(b) {
              var sel = String(c.barber_id) === String(b.id) ? 'selected' : '';
              var st = openShiftStatusOf(b.id), here = getMyBranchId();
              var note = !st ? ' (belum buka shift)'
                : (here && st.branch_id && String(st.branch_id) !== String(here) ? ' (shift di ' + getBranchName(st.branch_id) + ')' : '');
              return '<option value="' + b.id + '" ' + sel + '>' + escapeHtml(b.name + note) + '</option>';
            }).join('');
          barberSelect =
            '<div style="margin-top:6px;">' +
              '<select class="form-control pos-sel" aria-label="Barber yang melayani" style="border-color:' + (!c.barber_id ? 'var(--danger)' : 'var(--border)') + ';" onchange="updateCartBarber(' + index + ', this.value)">' +
                opts +
              '</select>' +
            '</div>';
        } else if (productHasCommission(c.item_id)) {
          barberSelect =
            '<div style="margin-top:6px;">' +
              '<select class="form-control pos-sel" aria-label="Penjual produk" style="border-color:' + (!c.barber_id ? 'var(--danger)' : 'var(--border)') + ';" onchange="updateCartBarber(' + index + ', this.value)">' +
                '<option value="">-- Siapa yang menjual? --</option>' +
                posSellers().map(function(b) {
                  return '<option value="' + b.id + '"' + (String(c.barber_id) === String(b.id) ? ' selected' : '') + '>Dijual oleh ' + escapeHtml(b.name) + '</option>';
                }).join('') +
                '<option value="none"' + (c.barber_id === 'none' ? ' selected' : '') + '>Tanpa komisi (dijual kasir)</option>' +
              '</select>' +
            '</div>';
        }

        return '<div style="padding:10px 0;border-bottom:1px solid var(--border);">' +
          '<div style="display:flex;justify-content:space-between;align-items:flex-start;gap:8px;">' +
            '<div style="flex:1;min-width:0;">' +
              '<div style="font-weight:700;font-size:0.875rem;">' + escapeHtml(c.item_name) + '</div>' +
              '<div style="font-size:0.78rem;color:var(--text-muted);">' + formatRupiah(c.unit_price) + ' x ' + c.qty +
                (c.discount > 0 ? ' (-' + formatRupiah(c.discount) + ')' : '') + '</div>' +
            '</div>' +
            '<div style="font-weight:800;font-size:0.875rem;">' + formatRupiah(lineNet) + '</div>' +
          '</div>' +
          barberSelect +
          '<div style="display:flex;align-items:center;justify-content:space-between;margin-top:8px;gap:6px;">' +
            '<div style="display:flex;align-items:center;gap:6px;">' +
              '<button type="button" class="btn btn-secondary btn-sm pos-sq" aria-label="Kurangi" onclick="updateCartQty(' + index + ', -1)">&minus;</button>' +
              '<span style="font-weight:700;min-width:20px;text-align:center;">' + c.qty + '</span>' +
              '<button type="button" class="btn btn-secondary btn-sm pos-sq" aria-label="Tambah" onclick="updateCartQty(' + index + ', 1)">+</button>' +
            '</div>' +
            '<div style="display:flex;align-items:center;gap:6px;">' +
              '<button type="button" class="btn btn-soft btn-sm" onclick="promptItemDiscount(' + index + ')">Diskon</button>' +
              '<button type="button" class="btn btn-danger btn-sm pos-sq" aria-label="Hapus item" onclick="removeCartItem(' + index + ')"><i data-lucide="trash-2" style="width:16px;height:16px;"></i></button>' +
            '</div>' +
          '</div>' +
        '</div>';
      }).join('');

      if (!cartItemsHtml) {
        cartItemsHtml = '<div style="text-align:center;padding:24px 12px;color:var(--text-muted);font-size:0.85rem;">Belum ada item di keranjang. Pilih layanan atau produk dari katalog.</div>';
      }

      var subtotal = calc.subtotal, orderDiscountNominal = calc.discount, grandTotal = calc.total;
      var tipBarbers = posTipBarbers(), tipList = posTipList(), tipAmount = calc.tip;
      var dpAmt = calc.dp, payTotal = calc.due;
      var changeAmount = pos.paymentMethod === 'Tunai' ? Math.max(0, Number(pos.cashReceived || 0) - payTotal) : 0;

      var isSharedOutletPos = !getUserLinkedBarber();
      var shiftBarberSelectorHtml = '';
      if (isSharedOutletPos) {
        var shiftBarberOpts = '<option value="">-- Pilih Barber per Layanan --</option>' +
          posSellers().map(function(b) {
            var sel = String(pos.defaultShiftBarberId) === String(b.id) ? 'selected' : '';
            return '<option value="' + b.id + '" ' + sel + '>' + escapeHtml(b.name) + ' (' + escapeHtml(statusLabel(b.status)) + ')</option>';
          }).join('');
        shiftBarberSelectorHtml =
          '<div style="background:var(--primary-soft);border:1px solid var(--primary-border);border-radius:var(--radius-sm);padding:10px;margin-bottom:12px;">' +
            '<div style="display:flex;align-items:center;gap:6px;font-size:0.75rem;font-weight:700;color:var(--primary);margin-bottom:6px;">' +
              '<i data-lucide="monitor" style="width:14px;height:14px;"></i> Mode Kasir Outlet (1 Perangkat)' +
            '</div>' +
            '<select class="form-control pos-sel" aria-label="Barber untuk transaksi ini" onchange="setPosShiftBarber(this.value)">' +
              shiftBarberOpts +
            '</select>' +
          '</div>';
      }

      if (!pos.cart.length) pos.sheetOpen = false;
      document.body.classList.toggle('pos-sheet-lock', !!pos.sheetOpen && !APP_STATE.posRenderTarget);
      var html =
        '<div class="pos-layout">' +
          '<div>' +
            '<div class="pos-shift-top">' + posShiftTopHtml() + '</div>' +
            '<div class="card" style="margin-bottom:16px;">' +
              '<div style="display:flex;flex-wrap:wrap;gap:10px;justify-content:space-between;align-items:center;margin-bottom:12px;">' +
                '<div class="seg-tabs">' +
                  '<button type="button" class="seg-tab ' + (pos.tabFilter === 'ALL' ? 'active' : '') + '" onclick="setPosTab(\'ALL\')">Semua</button>' +
                  '<button type="button" class="seg-tab ' + (pos.tabFilter === 'SERVICE' ? 'active' : '') + '" onclick="setPosTab(\'SERVICE\')">Layanan</button>' +
                  '<button type="button" class="seg-tab ' + (pos.tabFilter === 'PRODUCT' ? 'active' : '') + '" onclick="setPosTab(\'PRODUCT\')">Produk</button>' +
                '</div>' +
                '<label class="pos-search"><i data-lucide="search"></i><input type="text" class="form-control" placeholder="Cari layanan / produk / SKU..." value="' + escapeHtml(pos.searchQuery) + '" oninput="setPosSearch(this.value)"></label>' +
              '</div>' +
              '<div class="pos-catalog-grid" id="posCatalog">' + catalogHtml + '</div>' +
            '</div>' +

            '<button type="button" class="btn btn-soft btn-block pos-history-btn" style="margin-bottom:16px;" onclick="navigateTo(\'transactions\')"><i data-lucide="receipt-text" style="width:16px;height:16px;"></i> Lihat Riwayat Transaksi</button>' +
          '</div>' +

          '<div class="pos-sheet-backdrop' + (pos.sheetOpen ? ' open' : '') + '" onclick="closePosSheet()"></div>' +
          '<div class="card pos-cart-panel' + (pos.sheetOpen ? ' open' : '') + '" id="posCartPanel">' +
            '<div class="pos-sheet-head">' +
              '<h3 style="font-size:1.05rem;font-weight:800;">Keranjang (' + pos.cart.length + ' item)</h3>' +
              '<div style="display:flex;gap:6px;">' +
                '<button type="button" class="btn btn-secondary btn-sm" onclick="confirmClearPos()">Reset</button>' +
                '<button type="button" class="btn btn-secondary btn-sm" onclick="closePosSheet()" aria-label="Tutup"><i data-lucide="x" style="width:16px;height:16px;"></i></button>' +
              '</div>' +
            '</div>' +
            '<div class="pos-cart-title" style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px;">' +
              '<h3 style="font-size:1.05rem;font-weight:800;">Keranjang Checkout</h3>' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="confirmClearPos()">Reset</button>' +
            '</div>' +

            posOwnerBranchHtml() +

            shiftBarberSelectorHtml +

            posCustomerBlockHtml() +

            '<div class="pos-cart-items" style="margin-bottom:12px;border-top:1px solid var(--border);">' +
              cartItemsHtml +
            '</div>' +

            '<div class="form-group">' +
              '<label class="form-label">Diskon Total</label>' +
              '<div style="display:flex;gap:8px;">' +
                '<select class="form-control" style="max-width:110px;" onchange="setPosDiscountType(this.value)">' +
                  '<option value="fixed" ' + (pos.discountType === 'fixed' ? 'selected' : '') + '>Rp</option>' +
                  '<option value="percent" ' + (pos.discountType === 'percent' ? 'selected' : '') + '>%</option>' +
                '</select>' +
                '<input type="number" id="posDiscInput" min="0" inputmode="numeric" class="form-control" placeholder="0" value="' + (Number(pos.discountValue) ? pos.discountValue : '') + '" oninput="setPosDiscountValue(this.value)">' +
              '</div>' + posDiscLimitHtml() +
            '</div>' +

            '<div class="form-group">' +
              '<label class="form-label">Metode Pembayaran</label>' +
              '<select class="form-control" onchange="setPosPaymentMethod(this.value)">' +
                '<option value="Tunai" ' + (pos.paymentMethod === 'Tunai' ? 'selected' : '') + '>Tunai</option>' +
                '<option value="QRIS" ' + (pos.paymentMethod === 'QRIS' ? 'selected' : '') + '>QRIS</option>' +
                '<option value="Transfer" ' + (pos.paymentMethod === 'Transfer' ? 'selected' : '') + '>Transfer Bank</option>' +
                '<option value="Debit" ' + (pos.paymentMethod === 'Debit' ? 'selected' : '') + '>Kartu Debit</option>' +
              '</select>' +
            '</div>' +

            posTipBlockHtml(tipBarbers) +

            (pos.paymentMethod === 'QRIS' ? posQrisHintHtml() : '') +

            (pos.paymentMethod === 'Tunai' ?
              '<div class="form-group">' +
                '<label class="form-label">Uang Tunai Diterima (Rp)</label>' +
                '<input type="number" id="posCashInput" min="0" inputmode="numeric" class="form-control" value="' + (pos.cashReceived || '') + '" placeholder="Masukkan nominal tunai..." oninput="setPosCashReceived(this.value, true)">' +
                '<div id="posCashQuick" style="display:flex;gap:6px;margin-top:8px;">' +
                  '<button type="button" class="btn ' + (payTotal > 0 && Number(pos.cashReceived) === payTotal ? 'btn-soft' : 'btn-secondary') + ' btn-sm" style="flex:1;padding:6px 8px;" onclick="setPosCashReceived(' + payTotal + ')">Uang Pas</button>' +
                  '<button type="button" class="btn ' + (Number(pos.cashReceived) === 50000 ? 'btn-soft' : 'btn-secondary') + ' btn-sm" style="flex:1;padding:6px 8px;" onclick="setPosCashReceived(50000)">50.000</button>' +
                  '<button type="button" class="btn ' + (Number(pos.cashReceived) === 100000 ? 'btn-soft' : 'btn-secondary') + ' btn-sm" style="flex:1;padding:6px 8px;" onclick="setPosCashReceived(100000)">100.000</button>' +
                '</div>' +
              '</div>' : '') +

            posRedeemHtml(calc) +

            '<div id="posSummary" style="background:#F5F7FB;border:1px solid var(--border);border-radius:var(--radius-sm);padding:12px;margin-bottom:14px;">' +
              '<div style="display:flex;justify-content:space-between;font-size:0.85rem;margin-bottom:4px;"><span>Subtotal</span><span>' + formatRupiah(subtotal) + '</span></div>' +
              (calc.redeem > 0 ? '<div style="display:flex;justify-content:space-between;font-size:0.85rem;margin-bottom:4px;color:#B7791F;"><span>Tukar ' + calc.points + ' poin</span><span>-' + formatRupiah(calc.redeem) + '</span></div>' : '') +
              '<div style="display:flex;justify-content:space-between;font-size:0.85rem;margin-bottom:6px;color:var(--danger);"><span>Diskon Total</span><span>-' + formatRupiah(orderDiscountNominal) + '</span></div>' +
              '<div style="display:flex;justify-content:space-between;font-size:1.15rem;font-weight:800;color:var(--primary);border-top:1px dashed var(--border);padding-top:6px;"><span>Total Bayar</span><span>' + formatRupiah(grandTotal) + '</span></div>' +
              (tipAmount > 0 ?
                tipList.map(function(t, k) { return '<div style="display:flex;justify-content:space-between;font-size:0.85rem;margin-top:' + (k ? 2 : 6) + 'px;color:#1F7A4D;"><span>Tip untuk ' + escapeHtml(getBarberName(t.barber_id)) + '</span><span>+' + formatRupiah(t.amount) + '</span></div>'; }).join('') +
                '<div style="display:flex;justify-content:space-between;font-size:0.95rem;font-weight:800;"><span>Dibayar pelanggan</span><span>' + formatRupiah(grandTotal + tipAmount) + '</span></div>' : '') +
              (dpAmt > 0 ?
                '<div style="display:flex;justify-content:space-between;font-size:0.85rem;margin-top:6px;color:#1F7A4D;"><span>DP booking (sudah dibayar)</span><span>-' + formatRupiah(dpAmt) + '</span></div>' +
                '<div style="display:flex;justify-content:space-between;font-size:1.05rem;font-weight:800;color:var(--primary);"><span>Sisa bayar</span><span>' + formatRupiah(payTotal) + '</span></div>' : '') +
              (pos.paymentMethod === 'Tunai' ?
                '<div style="display:flex;justify-content:space-between;font-size:0.875rem;font-weight:700;margin-top:6px;"><span>Kembalian</span><span>' + formatRupiah(changeAmount) + '</span></div>' : '') +
            '</div>' +

            posShiftGateHtml() +
            '<div class="pos-pay">' +
            '<div class="pos-pay-sum" id="posPayTotal"><span>' + (pos.paymentMethod === 'Tunai' && changeAmount > 0 ? 'Kembalian ' + formatRupiah(changeAmount) : 'Yang harus dibayar') + '</span><b>' + formatRupiah(payTotal) + '</b></div>' +
            '<button type="button" class="btn btn-primary btn-block" onclick="checkoutPos()"' + (posShiftBlock() ? ' disabled style="opacity:.55;cursor:not-allowed;"' : '') + '>' +
              '<i data-lucide="check-circle" style="width:18px;height:18px;"></i> Proses Pembayaran' +
            '</button>' +
            '</div>' +
          '</div>' +
        '</div>' +

        '<div class="mobile-pos-bar' + (pos.cart.length ? '' : ' empty') + '">' +
          '<div>' +
            '<div style="font-size:0.72rem;color:var(--text-muted);font-weight:600;display:flex;align-items:center;gap:6px;"><i data-lucide="shopping-cart" style="width:15px;height:15px;"></i> Keranjang (' + pos.cart.length + ' item)</div>' +
            '<div id="posMobileTotal" style="font-size:1.05rem;font-weight:800;color:var(--primary);">' + formatRupiah(payTotal) + '</div>' +
          '</div>' +
          '<button type="button" class="btn btn-primary btn-sm" onclick="scrollToCart()">Bayar</button>' +
        '</div>';

      if (APP_STATE.posRenderTarget) { APP_STATE.posRenderTarget.innerHTML = html; return; }
      var oldPanel = document.getElementById('posCartPanel'), keepScroll = oldPanel ? oldPanel.scrollTop : 0;
      document.getElementById('mainContent').innerHTML = html;
      if (keepScroll) document.getElementById('posCartPanel').scrollTop = keepScroll;
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    /* Satu-satunya hitungan tagihan: dipakai tampilan maupun saat bayar. */
    function posCalc() {
      var pos = APP_STATE.pos, sub = 0;
      pos.cart.forEach(function(c) {
        var gross = Number(c.unit_price) * Number(c.qty);
        if (Number(c.discount || 0) > gross) c.discount = gross; // jumlah dikurangi setelah diberi diskon
        sub += gross - Number(c.discount || 0);
      });
      var rate = Number((APP_STATE.data.settings || {}).loyalty_redemption_rate || 1000);
      var cust = pos.selectedCustomerId ? APP_STATE.data.customers.find(function(c) { return c.id === pos.selectedCustomerId; }) : null;
      var maxPts = cust && rate > 0 && planAllows('loyalty') ? Math.max(0, Math.min(Math.floor(Number(cust.loyalty_points || 0)), Math.floor(sub / rate))) : 0;
      var pts = Math.min(maxPts, Math.floor(Number(pos.redeemPoints || 0)));
      var redeem = pts * rate, v = Number(pos.discountValue || 0);
      var disc = Math.min(sub - redeem, pos.discountType === 'percent' ? Math.round(sub * Math.min(100, v) / 100) : v);
      var total = sub - disc - redeem, tip = posTipTotal(), dp = Math.min(posBookingDp(), total);
      return { subtotal: sub, rate: rate, custPoints: cust ? Number(cust.loyalty_points || 0) : 0, maxPoints: maxPts, points: pts, redeem: redeem, discount: disc, total: total, tip: tip, dp: dp, due: total + tip - dp };
    }
    function posRedeemHtml(calc) {
      if (!APP_STATE.pos.selectedCustomerId || !planAllows('loyalty') || calc.rate <= 0) return '';
      return '<div class="pos-redeem">' +
        '<div class="pos-redeem-top"><label for="posRedeem"><i data-lucide="star" style="width:14px;height:14px;vertical-align:text-bottom;"></i> Tukar poin</label>' +
          '<span>Punya ' + calc.custPoints + ' poin &middot; 1 poin = ' + formatRupiah(calc.rate) + '</span></div>' +
        (calc.maxPoints > 0 ?
          '<div style="display:flex;gap:6px;align-items:center;">' +
            '<input type="number" id="posRedeem" inputmode="numeric" min="0" max="' + calc.maxPoints + '" step="1" class="form-control" placeholder="Jumlah poin (maks. ' + calc.maxPoints + ')" value="' + (calc.points || '') + '" oninput="setPosRedeemPoints(this.value, true)" onchange="setPosRedeemPoints(this.value)">' +
            '<button type="button" class="btn btn-secondary btn-sm" style="white-space:nowrap;" onclick="setPosRedeemPoints(' + calc.maxPoints + ')">Tukar Semua</button>' +
          '</div>' : '<div class="pos-redeem-none">' + (calc.custPoints > 0 ? 'Tagihan belum cukup untuk menukar 1 poin.' : 'Belum ada poin yang bisa ditukar.') + '</div>') +
      '</div>';
    }
    /* Harga di keranjang mengikuti daftar harga terbaru (database menolak harga yang berbeda) */
    function posBookingLine(srv, apt) {
      var price = (apt.price != null && apt.price !== '') ? Number(apt.price) : Number(srv.price);
      return { unit_price: Math.max(Number(srv.price), price), discount: Math.max(0, Number(srv.price) - price) };
    }
    function syncCartPrices() {
      var changed = [];
      (APP_STATE.pos.cart || []).forEach(function(c) {
        var isSrv = c.item_type === 'service';
        var x = (APP_STATE.data[isSrv ? 'services' : 'products'] || []).find(function(i) { return i.id === c.item_id; });
        if (!x) return;
        var apt = c.booking ? (APP_STATE.data.appointments || []).find(function(a) { return a.id === APP_STATE.pos.linkedAppointmentId; }) : null;
        var line = apt ? posBookingLine(x, apt) : { unit_price: Number(isSrv ? x.price : x.sell_price) };
        if (line.unit_price === Number(c.unit_price)) return;
        Object.assign(c, line);
        if (!apt && Number(c.discount || 0) > c.unit_price * c.qty) c.discount = 0;
        changed.push(x.name + ' menjadi ' + formatRupiah(line.unit_price));
      });
      if (changed.length) setTimeout(function() { showToast('warning', 'Harga berubah: ' + changed.join(', ')); }, 0);
    }
    /* Batas diskon per jabatan, diatur Owner. Kosong = tanpa batas. */
    function posDiscLimitHtml() {
      var s = APP_STATE.data.settings || {}, role = (APP_STATE.currentUser || {}).role;
      var lim = function(k) { return /^\d{1,3}$/.test(s[k] || '') ? s[k] + '%' : 'tanpa batas'; };
      if (role === 'owner') return '<div class="pos-lim">Batas diskon: Kasir ' + lim('pos_discount_max_admin') + ', Barber ' + lim('pos_discount_max_barber') + ' <button type="button" onclick="openDiscLimitModal()">Atur</button></div>';
      var mine = lim('pos_discount_max_' + role);
      return mine === 'tanpa batas' ? '' : '<div class="pos-lim">Maksimal ' + mine + ' dari harga, termasuk diskon per item.</div>';
    }
    function openDiscLimitModal() {
      var s = APP_STATE.data.settings || {};
      var f = function(id, label, k) { return '<div class="form-group"><label class="form-label" for="' + id + '">' + label + '</label><input type="number" id="' + id + '" class="form-control" inputmode="numeric" min="0" max="100" step="1" placeholder="Tanpa batas" value="' + escapeHtml(s[k] || '') + '"></div>'; };
      openModal('<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:6px;">Batas Diskon di Kasir</h3>' +
        '<p style="font-size:0.85rem;color:var(--text-muted);margin-bottom:14px;">Persen maksimal dari harga dalam satu transaksi. Tukar poin dan harga khusus booking tidak dihitung. Kosongkan jika tanpa batas. Owner dan Manajer tidak dibatasi.</p>' +
        '<form onsubmit="submitDiscLimit(event)">' + f('dlAdmin', 'Kasir (%)', 'pos_discount_max_admin') + f('dlBarber', 'Barber (%)', 'pos_discount_max_barber') +
        '<div style="display:flex;gap:8px;"><button type="button" class="btn btn-secondary" style="flex:1;" onclick="closeModal()">Batal</button><button type="submit" class="btn btn-primary" style="flex:2;">Simpan</button></div></form>');
    }
    function submitDiscLimit(event) {
      event.preventDefault();
      var v = function(id) { var x = document.getElementById(id).value.trim(); return x === '' ? '' : String(Math.min(100, Math.max(0, Math.round(Number(x) || 0)))); };
      var payload = { pos_discount_max_admin: v('dlAdmin'), pos_discount_max_barber: v('dlBarber') };
      showLoading('Menyimpan batas diskon...');
      google.script.run
        .withSuccessHandler(function() {
          hideLoading(); closeModal();
          Object.assign(APP_STATE.data.settings = APP_STATE.data.settings || {}, payload);
          renderActivePage();
          showToast('success', 'Batas diskon disimpan.');
        })
        .withFailureHandler(handleServerError)
        .saveShopSettings(APP_STATE.authToken, payload);
    }

    /* Perbarui sebagian halaman Kasir saja (tanpa mengganti kolom yang sedang diketik),
       agar keyboard HP tidak tertutup dan halaman tidak melompat ke atas. */
    function patchPosPage(ids) {
      if (!document.getElementById('posSummary')) { renderPosPage(); return; }
      var tmp = document.createElement('div');
      APP_STATE.posRenderTarget = tmp;
      try { renderPosPage(); } finally { APP_STATE.posRenderTarget = null; }
      ids.forEach(function(id) {
        var cur = document.getElementById(id), next = tmp.querySelector('#' + id);
        if (cur && next) cur.innerHTML = next.innerHTML;
      });
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }
    var POS_TOTAL_PARTS = ['posSummary', 'posCashQuick', 'posMobileTotal', 'posPayTotal'];

    /* Tip: hanya untuk barber yang melayani layanan di keranjang */
    function posTipBarbers() {
      var ids = [];
      (APP_STATE.pos.cart || []).forEach(function(c) {
        if (c.item_type === 'service' && c.barber_id && ids.indexOf(String(c.barber_id)) === -1) ids.push(String(c.barber_id));
      });
      return ids;
    }
    // tip per barber yang (masih) melayani di keranjang: [{barber_id, amount}]
    function posTipList() {
      var tips = APP_STATE.pos.tips || {};
      return posTipBarbers().map(function(id) { return { barber_id: id, amount: Math.max(0, Math.round(Number(tips[id] || 0))) }; })
        .filter(function(t) { return t.amount > 0; });
    }
    function posTipTotal() {
      return posTipList().reduce(function(s, t) { return s + t.amount; }, 0);
    }
    /* Bagian tip di keranjang: tertutup (satu tombol) sampai kasir membukanya */
    function posTipBlockHtml(tipBarbers) {
      if (!tipBarbers.length) return '';
      var pos = APP_STATE.pos, tips = pos.tips || {};
      var total = posTipTotal();
      if (!pos.tipOpen && !total) {
        return '<button type="button" class="pos-tip-add" onclick="togglePosTip(true)">' +
          '<i data-lucide="hand-coins" style="width:16px;height:16px;"></i> Tambah tip untuk barber' +
          '<span>opsional</span></button>';
      }
      var many = tipBarbers.length > 1;
      return '<div class="pos-tip-box">' +
        '<div class="pos-tip-head"><span><i data-lucide="hand-coins" style="width:15px;height:15px;"></i> Tip untuk barber</span>' +
          '<button type="button" class="pos-tip-x" onclick="togglePosTip(false)" title="Hapus semua tip">Batal</button>' +
        '</div>' +
        tipBarbers.map(function(id) {
          var v = Number(tips[id] || 0);
          return '<label class="pos-tip-row">' +
            '<span class="nm">' + escapeHtml(getBarberName(id)) + '</span>' +
            '<span class="pos-tip-inp"><em>Rp</em><input type="number" min="0" inputmode="numeric" class="form-control" placeholder="0" value="' + (v || '') + '" oninput="setPosTip(\'' + id + '\', this.value)"></span>' +
          '</label>';
        }).join('') +
        '<div class="pos-tip-note">' + (many ? 'Isi hanya barber yang menerima tip. ' : '') + 'Tip tidak masuk omzet; diambil dari laci saat tutup shift.</div>' +
      '</div>';
    }
    function togglePosTip(open) {
      APP_STATE.pos.tipOpen = !!open;
      if (!open) APP_STATE.pos.tips = {};
      renderPosPage();
      if (open) {
        var inp = document.querySelector('.pos-tip-box input');
        if (inp) inp.focus();
      }
    }
    function setPosTip(id, val) {
      if (!APP_STATE.pos.tips) APP_STATE.pos.tips = {};
      APP_STATE.pos.tips[id] = Math.max(0, Math.round(Number(val || 0)));
      patchPosPage(POS_TOTAL_PARTS);
    }

    function quickAddService(id) {
      navigateTo('pos');
      addPosItem('service', id);
    }

    function scrollToCart() {
      if (window.matchMedia('(max-width: 767px)').matches) {
        if (!APP_STATE.pos.cart.length) { showToast('warning', 'Keranjang masih kosong.'); return; }
        APP_STATE.pos.sheetOpen = true;
        renderPosPage();
        return;
      }
      var el = document.getElementById('posCartPanel');
      if (el) el.scrollIntoView({ behavior: 'smooth' });
    }
    function closePosSheet() {
      APP_STATE.pos.sheetOpen = false;
      document.body.classList.remove('pos-sheet-lock');
      var p = document.getElementById('posCartPanel'), bd = document.querySelector('.pos-sheet-backdrop');
      if (p) p.classList.remove('open');
      if (bd) bd.classList.remove('open');
    }

    function setPosTab(tab) {
      APP_STATE.pos.tabFilter = tab;
      renderPosPage();
    }

    function setPosSearch(val) {
      APP_STATE.pos.searchQuery = val;
      patchPosPage(['posCatalog']);
    }

    function getDefaultBarberId() {
      var barbers = APP_STATE.data.barbers || [];
      if (barbers.length === 0) return '';

      // Prioritas 1 (Role Barber / perangkat masing-masing): Barber yang terhubung dengan akun login
      var linkedBarber = getUserLinkedBarber();
      if (linkedBarber) return linkedBarber.id;

      // Prioritas 2 (Role Kasir 1 perangkat outlet): Barber yang dipilih pada selector transaksi ini
      if (APP_STATE.pos.defaultShiftBarberId) {
        var shiftBarber = barbers.find(function(b) {
          return String(b.id) === String(APP_STATE.pos.defaultShiftBarberId);
        });
        if (shiftBarber) return shiftBarber.id;
      }

      // Prioritas 3 (Role Kasir 1 perangkat outlet): Barber favorit dari pelanggan yang dipilih
      if (APP_STATE.pos.selectedCustomerId) {
        var cust = (APP_STATE.data.customers || []).find(function(c) {
          return String(c.id) === String(APP_STATE.pos.selectedCustomerId);
        });
        if (cust && cust.favorite_barber_id) {
          var favBarber = barbers.find(function(b) {
            return String(b.id) === String(cust.favorite_barber_id);
          });
          if (favBarber) return favBarber.id;
        }
      }

      // Pada mode Kasir (1 perangkat outlet), biarkan kosong agar kasir wajib memilih barber yang melayani
      return '';
    }

    /* Penjual produk berkomisi: hanya barber (bukan kasir). Terisi otomatis dari barber yang melayani di keranjang;
       'none' = sengaja tanpa komisi, kosong = belum dipilih. */
    function productHasCommission(id) {
      var p = (APP_STATE.data.products || []).find(function(x) { return x.id === id; });
      return !!p && Number(p.commission_value || 0) > 0;
    }
    function posSellers() {
      return (APP_STATE.data.barbers || []).filter(function(b) { return (b.staff_role || 'barber') !== 'cashier'; });
    }
    function syncCartSellers() {
      var sellers = posSellers();
      var ok = function(id) { return !!id && sellers.some(function(b) { return String(b.id) === String(id); }); };
      var cart = APP_STATE.pos.cart || [], linked = getUserLinkedBarber();
      var auto = cart.filter(function(c) { return c.item_type === 'service' && ok(c.barber_id); }).map(function(c) { return c.barber_id; })[0] ||
        (linked && ok(linked.id) ? linked.id : '') || (ok(APP_STATE.pos.defaultShiftBarberId) ? APP_STATE.pos.defaultShiftBarberId : '');
      cart.forEach(function(c) {
        if (c.item_type !== 'product') return;
        if (!productHasCommission(c.item_id)) c.barber_id = '';
        else if (!c.barberManualOverride) c.barber_id = auto;
      });
    }

    function setPosShiftBarber(barberId) {
      APP_STATE.pos.defaultShiftBarberId = barberId;
      APP_STATE.pos.cart.forEach(function(item) {
        if (item.item_type === 'service' && !item.barberManualOverride) {
          item.barber_id = barberId;
        }
      });
      renderPosPage();
    }

    function setPosCustomer(customerId) {
      APP_STATE.pos.selectedCustomerId = customerId;
      APP_STATE.pos.redeemPoints = 0; // Reset tukar poin saat ganti pelanggan
      if (!getUserLinkedBarber()) {
        var defaultBarberId = getDefaultBarberId();
        APP_STATE.pos.cart.forEach(function(item) {
          if (item.item_type === 'service' && !item.barberManualOverride) {
            item.barber_id = defaultBarberId;
          }
        });
      }
      renderPosPage();
    }

    function addPosItem(type, id) {
      if (type === 'service') {
        var srv = APP_STATE.data.services.find(function(s) { return s.id === id; });
        if (!srv) return;
        APP_STATE.pos.cart.push({
          item_type: 'service',
          item_id: srv.id,
          item_name: srv.name,
          barber_id: getDefaultBarberId(),
          barberManualOverride: false,
          qty: 1,
          unit_price: Number(srv.price),
          discount: 0
        });
      } else {
        var prod = APP_STATE.data.products.find(function(p) { return p.id === id; });
        var left = prod ? productStock(prod, posStockBranch()) : 0;
        if (left <= 0) {
          showToast('warning', 'Stok produk habis.');
          return;
        }
        var existing = APP_STATE.pos.cart.find(function(c) { return c.item_type === 'product' && c.item_id === id; });
        if (existing) {
          if (existing.qty + 1 > left) {
            showToast('warning', 'Melebihi stok tersedia (' + left + ').');
            return;
          }
          existing.qty += 1;
        } else {
          APP_STATE.pos.cart.push({
            item_type: 'product',
            item_id: prod.id,
            item_name: prod.name,
            barber_id: '',
            qty: 1,
            unit_price: Number(prod.sell_price),
            discount: 0
          });
        }
      }
      renderPosPage();
    }

    function updateCartQty(index, delta) {
      var item = APP_STATE.pos.cart[index];
      if (!item) return;
      var next = item.qty + delta;
      if (next <= 0) {
        removeCartItem(index);
        return;
      } else {
        if (item.item_type === 'product') {
          var prod = APP_STATE.data.products.find(function(p) { return p.id === item.item_id; });
          var max = prod ? productStock(prod, posStockBranch()) : next;
          if (delta > 0 && next > max) {
            showToast('warning', 'Stok maksimal ' + max);
            return;
          }
        }
        item.qty = next;
        if (Number(item.discount || 0) > item.unit_price * next) {
          item.discount = 0;
          showToast('warning', 'Diskon ' + item.item_name + ' dihapus karena melebihi harganya. Isi ulang bila perlu.');
        }
      }
      renderPosPage();
    }

    function updateCartBarber(index, barberId) {
      if (APP_STATE.pos.cart[index]) {
        APP_STATE.pos.cart[index].barber_id = barberId;
        APP_STATE.pos.cart[index].barberManualOverride = true;
        renderPosPage();
      }
    }

    function removeCartItem(index) {
      APP_STATE.pos.cart.splice(index, 1);
      // keranjang kosong: jangan bawa booking, DP, atau potongan ke pelanggan berikutnya
      if (!APP_STATE.pos.cart.length && APP_STATE.pos.linkedAppointmentId) resetPos();
      renderPosPage();
    }

    // DP booking yang sudah dibayar untuk booking yang sedang dibayar di kasir
    function posBookingDp() {
      var id = APP_STATE.pos.linkedAppointmentId;
      if (!id) return 0;
      var apt = (APP_STATE.data.appointments || []).find(function(a) { return a.id === id; });
      return apt && apt.dp_status === 'paid' ? Number(apt.dp_amount || 0) : 0;
    }

    function confirmClearPos() {
      var pos = APP_STATE.pos;
      if (!pos.cart.length) { clearPosCart(); return; }
      Swal.fire({ icon: 'warning', title: 'Kosongkan keranjang?', text: pos.cart.length + ' item, pelanggan, dan diskon di keranjang akan dihapus.',
        showCancelButton: true, confirmButtonText: 'Ya, kosongkan', cancelButtonText: 'Batal', confirmButtonColor: '#C2412F'
      }).then(function(res) { if (res.isConfirmed) clearPosCart(); });
    }
    function clearPosCart() { resetPos(); renderPosPage(); }
    function resetPos() {
      APP_STATE.pos.clientRef = '';
      APP_STATE.pos.paymentMethod = 'Tunai';
      APP_STATE.pos.discountType = 'fixed';
      APP_STATE.pos.cart = [];
      APP_STATE.pos.discountValue = 0;
      APP_STATE.pos.cashReceived = 0;
      APP_STATE.pos.tips = {};
      APP_STATE.pos.tipOpen = false;
      APP_STATE.pos.redeemPoints = 0;
      APP_STATE.pos.defaultShiftBarberId = '';
      APP_STATE.pos.linkedAppointmentId = '';
      APP_STATE.pos.selectedCustomerId = '';
      APP_STATE.pos.custQuery = '';
      APP_STATE.pos.custPhone = '';
    }

    /* ---------- Pelanggan di Kasir: saran nama saat mengetik ---------- */
    var ID_MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun', 'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des'];
    function customerLastVisit(custId) {
      var byServer = APP_STATE.data.customerLastVisit;
      var last = (byServer && byServer[custId]) || '';
      if (!byServer) (APP_STATE.data.transactions || []).forEach(function(t) {
        if (t.customer_id === custId && t.status === 'paid' && String(t.created_at) > last) last = String(t.created_at);
      });
      if (!last) return 'Belum pernah';
      var d = last.slice(0, 10).split('-');
      return Number(d[2]) + ' ' + ID_MONTHS[Number(d[1]) - 1] + ' ' + d[0];
    }

    function findCustomerSuggestions(raw) {
      var q = String(raw || '').trim().toLowerCase().replace(/\s+/g, ' ');
      if (q.length < 2) return [];
      var res = [];
      (APP_STATE.data.customers || []).forEach(function(c) {
        var n = String(c.name || '').toLowerCase();
        var rank = -1, pos = -1;
        if (n.indexOf(q) === 0) { rank = 0; pos = 0; }
        else {
          var m = n.search(new RegExp('(^|[\\s.,\'-])' + q.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
          if (m !== -1) { rank = 1; pos = n.indexOf(q, m); }
          else if ((pos = n.indexOf(q)) !== -1) rank = 2;
        }
        if (rank !== -1) res.push({ c: c, rank: rank, pos: pos, len: q.length });
      });
      res.sort(function(a, b) { return a.rank - b.rank || String(a.c.name).length - String(b.c.name).length || String(a.c.name).localeCompare(String(b.c.name), 'id'); });
      return res.slice(0, 5);
    }

    function highlightName(name, pos, len) {
      name = String(name || '');
      if (pos < 0) return escapeHtml(name);
      return escapeHtml(name.slice(0, pos)) + '<mark class="cs-hl">' + escapeHtml(name.slice(pos, pos + len)) + '</mark>' + escapeHtml(name.slice(pos + len));
    }

    function custSuggestHtml() {
      var pos = APP_STATE.pos;
      var raw = String(pos.custQuery || '');
      var q = raw.trim();
      if (q.length < 2) return '';
      var list = findCustomerSuggestions(q);
      if (!list.length) {
        if (q.length < 3) return '';
        return '<div class="cs-box"><div class="cs-empty">Pelanggan "' + escapeHtml(q) + '" belum terdaftar.</div>' +
          '<button type="button" class="cs-new" onclick="saveTypedCustomer()"><i data-lucide="user-plus" style="width:16px;height:16px;"></i> Simpan sebagai pelanggan baru</button></div>';
      }
      return '<div class="cs-box">' + list.map(function(r) {
        var c = r.c;
        return '<button type="button" class="cs-item" onclick="pickPosCustomer(\'' + c.id + '\')">' +
          '<span class="cs-av">' + escapeHtml(String(c.name || '?').charAt(0).toUpperCase()) + '</span>' +
          '<span class="cs-main"><span class="cs-name">' + highlightName(c.name, r.pos, r.len) + '</span>' +
          '<span class="cs-meta">' + escapeHtml(c.phone || '-') + ' &middot; Terakhir: ' + escapeHtml(customerLastVisit(c.id)) + '</span></span>' +
          '<span class="cs-pts">' + Number(c.loyalty_points || 0) + ' poin</span>' +
        '</button>';
      }).join('') + '</div>';
    }

    function onPosCustInput(val) {
      APP_STATE.pos.custQuery = val;
      var box = document.getElementById('posCustSuggest');
      if (box) {
        box.innerHTML = custSuggestHtml();
        if (typeof lucide !== 'undefined') lucide.createIcons();
      }
    }

    function onPosCustPhone(val) {
      APP_STATE.pos.custPhone = val;
    }

    function pickPosCustomer(id) {
      APP_STATE.pos.custQuery = '';
      APP_STATE.pos.custPhone = '';
      setPosCustomer(id);
    }

    function clearPosCustomer() {
      setPosCustomer('');
      setTimeout(function() { var el = document.getElementById('posCustName'); if (el) el.focus(); }, 0);
    }

    function saveTypedCustomer() {
      openCustomerModal('', { name: String(APP_STATE.pos.custQuery || '').trim(), phone: APP_STATE.pos.custPhone || '' });
      setTimeout(function() {
        var ph = document.getElementById('cstPhone');
        if (ph && !ph.value) ph.focus();
      }, 50);
    }

    /* --- Scan kartu member di Kasir: kamera membaca QR "BSM|<id pelanggan>" lalu memilih pelanggan --- */
    function stopMemberScan() {
      var sc = APP_STATE.memberScan;
      if (!sc) return;
      sc.stop = true;
      if (sc.stream) sc.stream.getTracks().forEach(function(t) { t.stop(); });
      APP_STATE.memberScan = null;
    }
    function memberScanResult(text) {
      text = String(text || '').trim();
      if (text.indexOf('BSM|') !== 0) return { error: 'QR ini bukan kartu member toko.' };
      var id = text.slice(4);
      var c = (APP_STATE.data.customers || []).find(function(x) { return x.id === id; });
      return c ? { customer: c } : { error: 'Pelanggan tidak ditemukan di toko ini.' };
    }
    function memberScanPick(c) {
      stopMemberScan();
      closeModal();
      setPosCustomer(c.id);
      showToast('success', c.name + ' terpilih');
    }
    function openMemberScan() {
      stopMemberScan();
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:10px;">Scan Kartu Member</h3>' +
        '<div style="position:relative;background:#0B1B3F;border-radius:14px;overflow:hidden;aspect-ratio:1/1;">' +
          '<video id="memberScanVideo" playsinline muted style="width:100%;height:100%;object-fit:cover;display:block;"></video>' +
          '<div style="position:absolute;inset:18% 18%;border:3px solid rgba(255,255,255,.85);border-radius:18px;pointer-events:none;"></div>' +
        '</div>' +
        '<div id="memberScanMsg" style="font-size:0.82rem;color:var(--text-muted);margin:10px 0;min-height:20px;">Mengarahkan kamera ke QR di kartu pelanggan...</div>' +
        '<div style="display:flex;gap:8px;flex-wrap:wrap;justify-content:flex-end;">' +
          '<label class="btn btn-secondary" style="cursor:pointer;margin:0;">Pilih foto QR<input type="file" accept="image/*" style="display:none;" onchange="onMemberScanImage(this)"></label>' +
          '<button type="button" class="btn btn-secondary" onclick="stopMemberScan();closeModal()">Tutup</button>' +
        '</div>');
      var msg = function(t, bad) { var m = document.getElementById('memberScanMsg'); if (m) { m.textContent = t; m.style.color = bad ? 'var(--danger)' : 'var(--text-muted)'; } };
      var sc = APP_STATE.memberScan = { stop: false, stream: null, last: '' };
      if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) { msg('Kamera tidak tersedia di perangkat ini. Gunakan "Pilih foto QR".', true); return; }
      Promise.all([loadQrisLib('decode'), navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } }, audio: false })]).then(function(r) {
        if (sc.stop || APP_STATE.memberScan !== sc) { r[1].getTracks().forEach(function(t) { t.stop(); }); return; }
        sc.stream = r[1];
        var v = document.getElementById('memberScanVideo');
        if (!v) { stopMemberScan(); return; }
        v.srcObject = sc.stream; v.play().catch(function() {});
        var cv = document.createElement('canvas'), cx = cv.getContext('2d', { willReadFrequently: true });
        var tick = function() {
          if (sc.stop || !document.body.contains(v)) { stopMemberScan(); return; }
          if (v.videoWidth) {
            var scale = Math.min(1, 640 / v.videoWidth);
            cv.width = Math.round(v.videoWidth * scale); cv.height = Math.round(v.videoHeight * scale);
            cx.drawImage(v, 0, 0, cv.width, cv.height);
            var d = cx.getImageData(0, 0, cv.width, cv.height);
            var res = jsQR(d.data, cv.width, cv.height, { inversionAttempts: 'dontInvert' });
            if (res && res.data && res.data !== sc.last) {
              sc.last = res.data;
              var out = memberScanResult(res.data);
              if (out.customer) { memberScanPick(out.customer); return; }
              msg(out.error, true);
            }
          }
          setTimeout(tick, 150);
        };
        tick();
      }).catch(function(e) {
        var denied = e && (e.name === 'NotAllowedError' || e.name === 'SecurityError');
        msg(denied ? 'Izin kamera ditolak. Izinkan kamera di browser, atau gunakan "Pilih foto QR".' : 'Kamera tidak bisa dibuka. Gunakan "Pilih foto QR".', true);
      });
    }
    function onMemberScanImage(input) {
      var file = input.files && input.files[0];
      if (!file) return;
      var msg = function(t) { var m = document.getElementById('memberScanMsg'); if (m) { m.textContent = t; m.style.color = 'var(--danger)'; } };
      loadQrisLib('decode').then(function() {
        return new Promise(function(resolve, reject) {
          var img = new Image();
          img.onload = function() {
            var scale = Math.min(1, 1600 / Math.max(img.width, img.height));
            var cv = document.createElement('canvas'); cv.width = Math.round(img.width * scale); cv.height = Math.round(img.height * scale);
            var cx = cv.getContext('2d'); cx.drawImage(img, 0, 0, cv.width, cv.height);
            var d = cx.getImageData(0, 0, cv.width, cv.height);
            var res = jsQR(d.data, cv.width, cv.height, { inversionAttempts: 'attemptBoth' });
            URL.revokeObjectURL(img.src);
            res ? resolve(res.data) : reject(new Error('QR tidak terbaca. Gunakan foto yang jelas dan tidak terpotong.'));
          };
          img.onerror = function() { reject(new Error('File bukan gambar yang dapat dibaca.')); };
          img.src = URL.createObjectURL(file);
        });
      }).then(function(text) {
        var out = memberScanResult(text);
        out.customer ? memberScanPick(out.customer) : msg(out.error);
      }).catch(function(e) { msg(e.message); });
      input.value = '';
    }

    function posCustomerBlockHtml() {
      var pos = APP_STATE.pos;
      var c = pos.selectedCustomerId ? (APP_STATE.data.customers || []).find(function(x) { return x.id === pos.selectedCustomerId; }) : null;
      if (c) {
        return '<div class="form-group"><label class="form-label">Pelanggan</label>' +
          '<div class="member-card">' +
            '<div class="mc-top">' +
              '<span class="mc-av">' + escapeHtml(String(c.name || '?').charAt(0).toUpperCase()) + '</span>' +
              '<div class="mc-id"><b>' + escapeHtml(c.name) + '</b><span>' + escapeHtml(c.phone || '-') + '</span></div>' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="clearPosCustomer()">Ganti</button>' +
            '</div>' +
            '<div class="mc-stats">' +
              '<div><small>Poin</small><b>' + Number(c.loyalty_points || 0) + '</b></div>' +
              '<div><small>Kunjungan</small><b>' + Number(c.total_visits || 0) + 'x</b></div>' +
              '<div><small>Terakhir</small><b>' + escapeHtml(customerLastVisit(c.id)) + '</b></div>' +
            '</div>' +
            (c.favorite_barber_id ? '<div class="mc-note"><i data-lucide="scissors" style="width:13px;height:13px;"></i> Barber favorit: ' + escapeHtml(getBarberName(c.favorite_barber_id)) + '</div>' : '') +
            (c.hair_notes ? '<div class="mc-note"><i data-lucide="notebook-pen" style="width:13px;height:13px;"></i> ' + escapeHtml(c.hair_notes) + '</div>' : '') +
          '</div></div>';
      }
      return '<div class="form-group cs-wrap">' +
          '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:5px;">' +
            '<label class="form-label" for="posCustName" style="margin:0;">Pelanggan</label>' +
            '<span style="display:flex;gap:6px;">' +
              '<button type="button" class="btn btn-soft btn-sm" style="min-height:28px;padding:2px 10px;font-size:0.72rem;" onclick="openMemberScan()"><i data-lucide="scan-line" style="width:13px;height:13px;"></i> Scan Kartu</button>' +
              '<button type="button" class="btn btn-soft btn-sm" style="min-height:28px;padding:2px 10px;font-size:0.72rem;" onclick="saveTypedCustomer()">+ Pelanggan Baru</button>' +
            '</span>' +
          '</div>' +
          '<label class="pos-search" style="max-width:none;"><i data-lucide="user"></i><input type="text" id="posCustName" class="form-control" autocomplete="off" placeholder="Ketik nama pelanggan..." value="' + escapeHtml(pos.custQuery || '') + '" oninput="onPosCustInput(this.value)"></label>' +
          '<div id="posCustSuggest">' + custSuggestHtml() + '</div>' +
          '<input type="tel" class="form-control" style="margin-top:8px;" placeholder="No. HP (opsional, untuk pelanggan baru)" value="' + escapeHtml(pos.custPhone || '') + '" oninput="onPosCustPhone(this.value)">' +
          '<div style="font-size:0.72rem;color:var(--text-muted);margin-top:5px;">Kosongkan untuk Pelanggan Umum (walk-in).</div>' +
        '</div>';
    }

    function promptItemDiscount(index) {
      var item = APP_STATE.pos.cart[index];
      if (!item) return;
      var maxLine = item.unit_price * item.qty;
      Swal.fire({
        title: 'Diskon Item',
        text: item.item_name + ' (Maks. ' + formatRupiah(maxLine) + ')',
        input: 'number',
        inputValue: item.discount || 0,
        inputAttributes: { min: 0, max: maxLine },
        showCancelButton: true,
        confirmButtonText: 'Terapkan',
        confirmButtonColor: '#1D4FCB'
      }).then(function(res) {
        if (res.isConfirmed) {
          var val = Number(res.value || 0);
          if (val < 0 || val > maxLine) {
            showToast('error', 'Nominal diskon tidak valid.');
            return;
          }
          item.discount = val;
          renderPosPage();
        }
      });
    }

    function setPosDiscountType(t) {
      APP_STATE.pos.discountType = t;
      renderPosPage();
    }

    function setPosDiscountValue(val) {
      APP_STATE.pos.discountValue = Math.max(0, Number(val || 0));
      patchPosPage(POS_TOTAL_PARTS);
    }

    function setPosRedeemPoints(val, typing) {
      APP_STATE.pos.redeemPoints = Math.max(0, Math.floor(Number(val || 0)));
      if (typing) patchPosPage(POS_TOTAL_PARTS); else { APP_STATE.pos.redeemPoints = posCalc().points; renderPosPage(); }
    }

    function setPosPaymentMethod(m) {
      APP_STATE.pos.paymentMethod = m;
      renderPosPage();
    }

    function setPosCashReceived(val, typing) {
      APP_STATE.pos.cashReceived = Math.max(0, Number(val || 0));
      if (typing) patchPosPage(POS_TOTAL_PARTS); else renderPosPage();
    }

    /* Yang memproses pembayaran wajib terdaftar sebagai staf & sedang buka shift */
    // Owner boleh bertransaksi di cabang mana saja. Cabang transaksi: pilihan di keranjang ->
    // filter Cabang di atas -> cabang shift Owner yang terbuka -> satu-satunya cabang aktif.
    function isOwnerPos() { return !!(APP_STATE.currentUser && APP_STATE.currentUser.role === 'owner'); }
    function posOwnerBranch() {
      var act = getActiveBranches();
      var ok = function(id) { return id && act.some(function(b) { return b.id === id; }); };
      var pos = APP_STATE.pos;
      if (ok(pos.ownerBranchId)) return pos.ownerBranchId;
      if (ok(APP_STATE.branchFilter)) return APP_STATE.branchFilter;
      var me = getMyStaffRow(), sh = me ? openShiftOf(me.id) : null;
      if (sh && ok(sh.branch_id)) return sh.branch_id;
      return act.length === 1 ? act[0].id : '';
    }
    // cabang yang stoknya dipakai Kasir; '' = Owner belum memilih cabang (tampil jumlah semua cabang)
    function posStockBranch() {
      if (isOwnerPos()) return posOwnerBranch();
      var act = getActiveBranches();
      return getMyBranchId() || (act.length === 1 ? act[0].id : '');
    }
    function setPosOwnerBranch(v) { APP_STATE.pos.ownerBranchId = v || ''; renderActivePage(); }
    function posOwnerBranchHtml() {
      if (!isOwnerPos()) return '';
      var act = getActiveBranches();
      if (act.length < 2) return '';
      var cur = posOwnerBranch();
      return '<div class="form-group" style="background:var(--primary-soft);border:1px solid var(--primary-border);border-radius:var(--radius-sm);padding:10px;margin-bottom:12px;">' +
        '<label class="form-label" for="posOwnerBranch" style="display:flex;align-items:center;gap:6px;color:var(--primary);font-size:0.78rem;">' +
          '<i data-lucide="map-pin" style="width:14px;height:14px;"></i> Cabang transaksi</label>' +
        '<select id="posOwnerBranch" class="form-control" style="min-height:36px;padding:4px 8px;font-size:0.85rem;" onchange="setPosOwnerBranch(this.value)">' +
          (cur ? '' : '<option value="">-- Pilih cabang --</option>') + branchOptionsHtml(cur, false) +
        '</select>' +
        '<div style="font-size:0.72rem;color:var(--text-muted);margin-top:4px;">Sebagai Owner, Anda bisa mencatat transaksi di cabang mana saja.</div>' +
      '</div>';
    }

    function posShiftBlock() {
      var me = getMyStaffRow();
      if (!me) return 'nostaff';
      if (!openShiftOf(me.id)) return 'noshift';
      return '';
    }
    function posShiftGateHtml() {
      var b = posShiftBlock();
      if (!b) return '';
      return '<div style="background:#FDECEC;border:1px solid #F5C2C2;color:#9B1C1C;border-radius:var(--radius-sm);padding:10px 12px;margin-bottom:12px;font-size:0.82rem;">' +
        (b === 'nostaff'
          ? '<b>Akun Anda belum terdaftar sebagai staf.</b> Daftarkan akun ini di menu Data Barber (misalnya sebagai Kasir), lalu buka shift untuk bisa menerima pembayaran.'
          : '<b>Anda belum buka shift.</b> Buka shift dan isi modal awal laci kas untuk bisa menerima pembayaran.' +
            '<div style="margin-top:8px;"><button type="button" class="btn btn-primary btn-sm" onclick="doShift(\'open\')">Buka Shift Sekarang</button></div>') +
      '</div>';
    }

    function posShiftTopHtml() {
      var b = posShiftBlock();
      if (!b) return '';
      if (b === 'nostaff') return '<div class="pos-shift-bar"><span><b>Akun belum terdaftar sebagai staf.</b> Daftarkan di Data Barber agar bisa menerima pembayaran.</span></div>';
      return '<div class="pos-shift-bar"><span><b>Belum buka shift.</b> Wajib sebelum menerima pembayaran.</span>' +
        '<button type="button" class="btn btn-primary btn-sm" onclick="doShift(\'open\')">Buka Shift</button></div>';
    }

    function posQrisHintHtml() {
      var bid = isOwnerPos() ? posOwnerBranch() : (getMyBranchId() || APP_STATE.branchFilter || '');
      if (!bid) { var act = getActiveBranches(); if (act.length === 1) bid = act[0].id; }
      var ok = bid && branchQris(bid);
      return '<div style="display:flex;gap:8px;align-items:flex-start;font-size:0.78rem;border-radius:10px;padding:8px 10px;margin:-4px 0 12px;' +
        (ok ? 'background:var(--primary-soft);color:var(--primary);">' : 'background:#F5F7FB;color:var(--text-muted);">') +
        '<i data-lucide="qr-code" style="width:15px;height:15px;flex-shrink:0;margin-top:1px;"></i><span>' +
        (ok ? 'QR pembayaran akan tampil setelah menekan <b>Proses Pembayaran</b>.'
            : (bid ? 'QRIS cabang ini belum dipasang' + (APP_STATE.currentUser.role === 'owner' ? ' (atur di menu Multi Cabang)' : '') + '. Pelanggan memindai QRIS di meja kasir.'
                   : 'Pilih cabang untuk menampilkan QRIS cabang.')) +
        '</span></div>';
    }

    function checkoutPos() {
      var gate = posShiftBlock();
      if (gate) {
        showToast('warning', gate === 'nostaff' ? 'Akun Anda belum terdaftar sebagai staf.' : 'Buka shift dulu sebelum menerima pembayaran.');
        return;
      }
      var pos = APP_STATE.pos;
      if (pos.cart.length === 0) {
        showToast('warning', 'Keranjang masih kosong.');
        return;
      }

      syncCartPrices();
      syncCartSellers();
      for (var i = 0; i < pos.cart.length; i++) {
        var c = pos.cart[i];
        if (c.item_type === 'product' && !c.barber_id && productHasCommission(c.item_id)) {
          Swal.fire({ icon: 'warning', title: 'Pilih Penjual', text: 'Produk "' + c.item_name + '" punya komisi. Pilih barber yang menjual, atau "Tanpa komisi" jika dijual kasir.', confirmButtonColor: '#1D4FCB' });
          return;
        }
        if (c.item_type === 'service' && !c.barber_id) {
          Swal.fire({ icon: 'warning', title: 'Pilih Barber', text: 'Silakan pilih barber untuk layanan "' + c.item_name + '".', confirmButtonColor: '#1D4FCB' });
          return;
        }
      }

      var calc = posCalc(), total = calc.total, tip = calc.tip, due = calc.due; // DP booking yang sudah dibayar memotong tagihan
      if (pos.paymentMethod === 'Tunai' && Number(pos.cashReceived || 0) < due) {
        Swal.fire({ icon: 'warning', title: 'Uang Tunai Kurang', text: 'Nominal tunai diterima kurang dari total tagihan' + (tip ? ' + tip' : '') + (due < total + tip ? ' setelah dipotong DP' : '') + ' (' + formatRupiah(due) + ').', confirmButtonColor: '#1D4FCB' });
        return;
      }

      var trxBranch = getMyBranchId();
      if (!trxBranch && APP_STATE.currentUser.role !== 'owner') {
        // toko satu cabang: staf tanpa cabang tugas bekerja di cabang itu (sama dengan my_work_branch())
        if (getActiveBranches().length === 1) trxBranch = getActiveBranches()[0].id;
        else if (getActiveBranches().length) {
          showToast('warning', 'Akun Anda belum ditugaskan ke cabang. Hubungi Owner.');
          return;
        }
      } else if (!trxBranch) trxBranch = APP_STATE.branchFilter || '';
      if (APP_STATE.currentUser.role === 'owner') {
        trxBranch = posOwnerBranch();
        if (!trxBranch && getActiveBranches().length > 1) {
          showToast('warning', 'Pilih "Cabang transaksi" di keranjang sebelum checkout.');
          return;
        }
      }
      // cabang bisa diganti setelah keranjang diisi
      var short = pos.cart.filter(function(c) {
        var prd = c.item_type === 'product' && APP_STATE.data.products.find(function(p) { return p.id === c.item_id; });
        return prd && c.qty > productStock(prd, trxBranch);
      })[0];
      if (short) {
        Swal.fire({ icon: 'warning', title: 'Stok tidak cukup', confirmButtonColor: '#1D4FCB',
          text: 'Stok "' + short.item_name + '"' + (isMultiStock() ? ' di ' + getBranchName(trxBranch) : '') + ' tersisa ' +
            productStock(APP_STATE.data.products.find(function(p) { return p.id === short.item_id; }), trxBranch) + '. Kurangi jumlahnya atau ganti cabang.' });
        return;
      }
      var payload = {
        branch_id: trxBranch,
        customer_id: pos.selectedCustomerId,
        appointment_id: pos.linkedAppointmentId,
        client_ref: pos.clientRef || (pos.clientRef = newClientRef()),
        items: pos.cart.map(function(c) { return c.barber_id === 'none' ? Object.assign({}, c, { barber_id: '' }) : c; }),
        discount_total: calc.discount + calc.redeem,
        redeem_points_rp: calc.redeem,
        payment_method: pos.paymentMethod,
        cash_received: pos.paymentMethod === 'Tunai' ? Number(pos.cashReceived || 0) : due,
        tips: posTipList()
      };

      var done = function(res) {
        clearPosCart();
        if (res.duplicate) APP_STATE.syncToast = 'Pembayaran ini sudah tersimpan sebelumnya (' + res.transaction.invoice_no + '), jadi tidak dicatat dua kali.';
        refreshAllData(false);
        showReceiptModal(res.transaction, res.items);
      };
      var failed = function(retry) {
        return function(err) {
          var msg = String((err && err.message) || err || '');
          if (/failed to fetch|load failed|networkerror|network request|timeout|koneksi/i.test(msg)) {
            hideLoading();
            Swal.fire({ icon: 'warning', title: 'Koneksi terputus', text: 'Belum pasti transaksinya tersimpan. Tekan Kirim Ulang saat internet kembali. Pembayaran yang sama tidak akan tercatat dua kali.',
              showCancelButton: true, confirmButtonText: 'Kirim Ulang', cancelButtonText: 'Nanti', confirmButtonColor: '#1D4FCB' }).then(function(r) { if (r.isConfirmed) retry(); });
          } else if (/Muat ulang data/i.test(msg)) {
            hideLoading();
            Swal.fire({ icon: 'warning', title: 'Periksa keranjang', text: msg, confirmButtonText: 'Muat ulang data', confirmButtonColor: '#1D4FCB' }).then(function() { refreshAllData(false); });
          } else handleServerError(err);
        };
      };
      var submit = function() {
        showLoading('Memproses transaksi...');
        google.script.run.withSuccessHandler(done).withFailureHandler(failed(submit)).createTransaction(APP_STATE.authToken, payload);
      };
      if (pos.paymentMethod === 'QRIS' && due > 0 && branchQris(trxBranch)) {
        // semua syarat diperiksa di server dulu, supaya pelanggan tidak membayar transaksi yang akan ditolak
        var check = function() {
          showLoading('Memeriksa transaksi...');
          google.script.run.withSuccessHandler(function(res) {
            if (res.duplicate) { done(res); return; }
            hideLoading();
            showPosQris(trxBranch, Number(res.due), submit);
          }).withFailureHandler(failed(check)).checkTransaction(APP_STATE.authToken, payload);
        };
        check();
        return;
      }
      submit();
    }
    function newClientRef() {
      if (window.crypto && crypto.randomUUID) return crypto.randomUUID();
      return Date.now().toString(36) + '-' + Math.random().toString(36).slice(2) + Math.random().toString(36).slice(2);
    }

    /* =========================================================================
       RIWAYAT TRANSAKSI (halaman sendiri)
       ========================================================================= */
    APP_STATE.trxFilter = { period: 'today', start: '', end: '', q: '', method: '', status: '' };

    function trxRange() {
      var f = APP_STATE.trxFilter, today = APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10);
      if (f.period === 'today') return [today, today];
      if (f.period === 'week') { var d = new Date(today); d.setDate(d.getDate() - 6); return [d.toISOString().slice(0, 10), today]; }
      if (f.period === 'month') return [today.slice(0, 7) + '-01', today];
      if (f.period === 'all') return ['0000-00-00', '9999-99-99'];
      return [f.start || today, f.end || today];
    }

    function setTrxFilter(key, val) {
      APP_STATE.trxFilter[key] = val;
      if (key === 'start' || key === 'end') APP_STATE.trxFilter.period = 'custom';
      renderTransactionsPage();
      if (key === 'q') {
        var el = document.getElementById('trxSearch');
        if (el) { el.focus(); var n = el.value.length; try { el.setSelectionRange(n, n); } catch (e) {} }
      }
    }

    function renderTransactionsPage() {
      var f = APP_STATE.trxFilter, r = trxRange();
      if (!historyReady(trxHistoryFrom())) return;
      var role = APP_STATE.currentUser.role;
      var canVoid = role === 'owner' || role === 'manager';
      var q = String(f.q || '').toLowerCase();
      var list = APP_STATE.data.transactions.filter(function(t) {
        var dt = String(t.created_at).slice(0, 10);
        if (dt < r[0] || dt > r[1]) return false;
        if (!inBranch(t)) return false;
        if (f.method && t.payment_method !== f.method) return false;
        if (f.status && t.status !== f.status) return false;
        if (q && String(t.invoice_no).toLowerCase().indexOf(q) === -1 && getCustomerName(t.customer_id).toLowerCase().indexOf(q) === -1) return false;
        return true;
      }).slice().sort(function(a, b) { return String(b.created_at).localeCompare(String(a.created_at)); });

      var paid = list.filter(function(t) { return t.status === 'paid'; });
      var sum = paid.reduce(function(a, t) { return a + Number(t.total || 0); }, 0);
      var voided = list.length - paid.length;

      var rows = list.map(function(t) {
        var isVoid = t.status === 'void';
        var its = APP_STATE.data.transactionItems.filter(function(i) { return i.transaction_id === t.id; });
        var names = its.map(function(i) { return i.item_name + (Number(i.qty) > 1 ? ' x' + i.qty : ''); }).join(', ');
        var when = String(t.created_at).slice(0, 16).replace('T', ' ').replace(' ', ' • ');
        return '<div class="trx-row' + (isVoid ? ' void' : '') + '">' +
          '<div class="trx-ic"><i data-lucide="' + (isVoid ? 'receipt' : 'receipt-text') + '"></i></div>' +
          '<div class="trx-main">' +
            '<div class="trx-top"><b>' + escapeHtml(t.invoice_no) + '</b><span class="badge ' + (isVoid ? 'badge-red' : 'badge-green') + '">' + (isVoid ? 'Dibatalkan' : 'Lunas') + '</span></div>' +
            '<div class="trx-sub">' + escapeHtml(getCustomerName(t.customer_id)) + ' &middot; ' + escapeHtml(t.payment_method || '-') + (getActiveBranches().length ? ' &middot; ' + escapeHtml(getBranchName(t.branch_id)) : '') + '</div>' +
            (names ? '<div class="trx-items">' + escapeHtml(names) + '</div>' : '') +
            '<div class="trx-when">' + escapeHtml(when) + '</div>' +
          '</div>' +
          '<div class="trx-side">' +
            '<div class="trx-total">' + formatRupiah(t.total) + '</div>' +
            '<div class="trx-act">' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="viewTransactionReceipt(\'' + t.id + '\')" title="Lihat / cetak struk"><i data-lucide="printer" style="width:14px;height:14px;"></i></button>' +
              (!isVoid && canVoid ? '<button type="button" class="btn btn-danger btn-sm" onclick="confirmVoidTransaction(\'' + t.id + '\', \'' + escapeHtml(t.invoice_no) + '\')" title="Void transaksi"><i data-lucide="x-circle" style="width:14px;height:14px;"></i></button>' : '') +
            '</div>' +
          '</div>' +
        '</div>';
      }).join('');

      var pb = function(id, label) {
        return '<button type="button" class="seg-tab ' + (f.period === id ? 'active' : '') + '" onclick="setTrxFilter(\'period\', \'' + id + '\')">' + label + '</button>';
      };
      var methods = ['Tunai', 'QRIS', 'Transfer', 'Debit'];

      var html =
        '<div class="card" style="margin-bottom:16px;">' +
          '<div class="trx-filters">' +
            '<div class="seg-tabs" style="overflow-x:auto;max-width:100%;">' + pb('today', 'Hari Ini') + pb('week', '7 Hari') + pb('month', 'Bulan Ini') + pb('all', 'Semua') + '</div>' +
            '<div class="trx-dates"><input type="date" class="form-control" value="' + (f.period === 'all' ? '' : r[0]) + '" onchange="setTrxFilter(\'start\', this.value)"><span>s/d</span><input type="date" class="form-control" value="' + (f.period === 'all' ? '' : r[1]) + '" onchange="setTrxFilter(\'end\', this.value)"></div>' +
          '</div>' +
          '<div class="trx-filters" style="margin-top:10px;">' +
            '<label class="pos-search" style="max-width:none;"><i data-lucide="search"></i><input id="trxSearch" type="text" class="form-control" placeholder="Cari invoice / pelanggan..." value="' + escapeHtml(f.q) + '" oninput="setTrxFilter(\'q\', this.value)"></label>' +
            '<select class="form-control" style="width:auto;min-width:140px;" onchange="setTrxFilter(\'method\', this.value)"><option value="">Semua metode</option>' +
              methods.map(function(m) { return '<option value="' + m + '"' + (f.method === m ? ' selected' : '') + '>' + m + '</option>'; }).join('') + '</select>' +
            '<select class="form-control" style="width:auto;min-width:130px;" onchange="setTrxFilter(\'status\', this.value)"><option value="">Semua status</option>' +
              '<option value="paid"' + (f.status === 'paid' ? ' selected' : '') + '>Paid</option><option value="void"' + (f.status === 'void' ? ' selected' : '') + '>Void</option></select>' +
          '</div>' +
        '</div>' +

        '<div class="kpi-grid trx-kpi">' +
          '<div class="card kpi-card dark"><div class="kpi-label">Total omzet</div><div class="kpi-val">' + formatRupiah(sum) + '</div></div>' +
          '<div class="card kpi-card"><div class="kpi-label">Transaksi paid</div><div class="kpi-val">' + paid.length + '</div></div>' +
          '<div class="card kpi-card"><div class="kpi-label">Void</div><div class="kpi-val">' + voided + '</div></div>' +
        '</div>' +

        '<div class="card" style="padding:6px 16px;">' +
          (rows || '<div style="text-align:center;color:var(--text-muted);padding:32px 10px;">Belum ada transaksi pada periode ini.</div>') +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    function viewTransactionReceipt(trxId) {
      var trx = APP_STATE.data.transactions.find(function(t) { return t.id === trxId; });
      if (!trx) return;
      var items = APP_STATE.data.transactionItems.filter(function(it) { return it.transaction_id === trxId; });
      showReceiptModal(trx, items);
    }

    function receiptSettings() {
      var s = APP_STATE.data.settings || {};
      return {
        paper: s.receipt_paper === '58' ? '58' : '80',
        showLogo: s.receipt_show_logo !== '0',
        showCashier: s.receipt_show_cashier !== '0',
        showPoints: s.receipt_show_points !== '0',
        header: s.receipt_header || '',
        footer: s.receipt_footer || ''
      };
    }
    // identitas di struk: cabang transaksi (jika ada), selain itu data toko
    function receiptShop(trx) {
      var s = APP_STATE.data.settings || {};
      var br = trx && trx.branch_id ? (APP_STATE.data.branches || []).find(function(b) { return b.id === trx.branch_id; }) : null;
      return {
        name: s.shop_name || 'BarberSync Pro',
        branch: br && getActiveBranches().length > 1 ? br.name : '',
        address: (br && br.address) || s.shop_address || '',
        phone: (br && br.phone) || s.shop_phone || ''
      };
    }
    function receiptCashierName(trx) {
      if (!trx || !trx.cashier_id) return '';
      var me = APP_STATE.currentUser || {};
      if (String(trx.cashier_id) === String(me.id)) return me.name || '';
      var b = (APP_STATE.data.barbers || []).find(function(x) { return x.user_id && String(x.user_id) === String(trx.cashier_id); });
      if (b) return b.name;
      var u = (APP_STATE.data.users || []).find(function(x) { return String(x.id) === String(trx.cashier_id); });
      return u ? u.name : '';
    }
    function receiptAmounts(trx) {
      var tip = Number(trx.tip_amount || 0), total = Number(trx.total || 0);
      var tips = Array.isArray(trx.tips) && trx.tips.length ? trx.tips
        : (tip > 0 && trx.tip_barber_id ? [{ barber_id: trx.tip_barber_id, amount: tip }] : []);
      var dp = Number(trx.dp_amount || 0);
      return { tip: tip, tips: tips, total: total, gross: total + tip, dp: dp, paid: total + tip - dp, cash: trx.payment_method === 'Tunai' };
    }
    // Poin loyalitas pelanggan pada saat transaksi (null bila tanpa pelanggan / transaksi lama / fitur tidak aktif)
    function receiptPoints(trx, cfg) {
      if (!cfg.showPoints || trx.points_balance == null || trx.points_balance === '' || !planAllows('loyalty')) return null;
      return { earned: Number(trx.points_earned || 0), redeemed: Number(trx.points_redeemed || 0), balance: Number(trx.points_balance || 0) };
    }
    function buildReceiptHtml(trx, items, cfg) {
      cfg = cfg || receiptSettings();
      var shop = receiptShop(trx), a = receiptAmounts(trx);
      var cashier = cfg.showCashier ? receiptCashierName(trx) : '';
      var row = function(l, r, cls) { return '<div class="rc-row' + (cls ? ' ' + cls : '') + '"><span>' + l + '</span><span>' + r + '</span></div>'; };
      var nl = function(t) { return escapeHtml(t).replace(/\n/g, '<br>'); };
      var itemLines = items.map(function(it) {
        var qty = Number(it.qty || 1);
        return '<div class="rc-item">' +
          row(escapeHtml(it.item_name), formatRupiah(it.subtotal)) +
          (qty > 1 || Number(it.discount) > 0 ? '<div class="rc-sub">' + qty + ' x ' + formatRupiah(it.unit_price) + (Number(it.discount) > 0 ? ' (disk. ' + formatRupiah(it.discount) + ')' : '') + '</div>' : '') +
          (it.barber_id ? '<div class="rc-sub">' + (it.item_type === 'product' ? 'Dijual oleh: ' : 'Barber: ') + escapeHtml(getBarberName(it.barber_id)) + '</div>' : '') +
        '</div>';
      }).join('');
      return '<div class="rc' + (cfg.paper === '58' ? ' w58' : '') + '">' +
        '<div class="rc-c">' +
          (cfg.showLogo ? '<img class="rc-logo app-logo-sync" data-logo-variant="full" src="' + escapeHtml(getActiveLogoSrc('full')) + '" alt="" onerror="handleLogoError(this, \'full\')">' : '') +
          '<div class="rc-shop">' + escapeHtml(shop.name) + '</div>' +
          (shop.branch ? '<div>' + escapeHtml(shop.branch) + '</div>' : '') +
          (shop.address ? '<div class="rc-sm">' + escapeHtml(shop.address) + '</div>' : '') +
          (shop.phone ? '<div class="rc-sm">Telp/WA: ' + escapeHtml(shop.phone) + '</div>' : '') +
          (cfg.header ? '<div class="rc-sm" style="margin-top:3px;">' + nl(cfg.header) + '</div>' : '') +
        '</div>' +
        (trx.status === 'void' ? '<div class="rc-void">VOID / BATAL</div>' : '') +
        '<hr class="rc-hr">' +
        row('No', escapeHtml(trx.invoice_no || '-'), 'rc-meta') +
        row('Tanggal', escapeHtml(String(trx.created_at || '').replace('T', ' ').slice(0, 16)), 'rc-meta') +
        (cashier ? row('Kasir', escapeHtml(cashier), 'rc-meta') : '') +
        row('Pelanggan', escapeHtml(getCustomerName(trx.customer_id)), 'rc-meta') +
        '<hr class="rc-hr">' +
        itemLines +
        '<hr class="rc-hr">' +
        row('Subtotal', formatRupiah(trx.subtotal)) +
        (Number(trx.discount_total) > 0 ? row('Diskon / poin', '-' + formatRupiah(trx.discount_total)) : '') +
        row('TOTAL', formatRupiah(a.total), 'rc-big') +
        (a.tip > 0 ? a.tips.map(function(t) { return row('Tip ' + escapeHtml(getBarberName(t.barber_id)), formatRupiah(t.amount)); }).join('') + row('Total dibayar', formatRupiah(a.gross), 'rc-big') : '') +
        (a.dp > 0 ? row('DP booking (sudah dibayar)', '-' + formatRupiah(a.dp)) + row('Sisa dibayar', formatRupiah(a.paid), 'rc-big') : '') +
        '<hr class="rc-hr">' +
        (a.cash
          ? row('Tunai', formatRupiah(trx.cash_received)) + row('Kembali', formatRupiah(trx.change_amount))
          : row('Pembayaran', escapeHtml(trx.payment_method) + ' ' + formatRupiah(a.paid))) +
        (function() {
          var pt = receiptPoints(trx, cfg);
          if (!pt) return '';
          return '<hr class="rc-hr">' +
            row('Poin didapat', '+' + pt.earned.toLocaleString('id-ID')) +
            (pt.redeemed > 0 ? row('Poin ditukar', '-' + pt.redeemed.toLocaleString('id-ID')) : '') +
            row('<b>Total poin Anda</b>', '<b>' + pt.balance.toLocaleString('id-ID') + '</b>');
        })() +
        (cfg.footer ? '<hr class="rc-hr"><div class="rc-c rc-sm">' + nl(cfg.footer) + '</div>' : '') +
      '</div>';
    }
    function receiptWaText(trx, items) {
      var cfg = receiptSettings(), shop = receiptShop(trx), a = receiptAmounts(trx);
      var L = [];
      L.push('*' + shop.name + '*' + (shop.branch ? ' - ' + shop.branch : ''));
      if (shop.address) L.push(shop.address);
      if (trx.status === 'void') L.push('*VOID / BATAL*');
      L.push('------------------------');
      L.push('No: ' + trx.invoice_no);
      L.push('Tanggal: ' + String(trx.created_at || '').replace('T', ' ').slice(0, 16));
      L.push('Pelanggan: ' + getCustomerName(trx.customer_id));
      L.push('------------------------');
      items.forEach(function(it) {
        L.push('- ' + it.item_name + (Number(it.qty) > 1 ? ' x' + it.qty : '') + ': ' + formatRupiah(it.subtotal) +
               (it.barber_id ? ' (' + getBarberName(it.barber_id) + ')' : ''));
      });
      L.push('------------------------');
      if (Number(trx.discount_total) > 0) L.push('Subtotal: ' + formatRupiah(trx.subtotal), 'Diskon/poin: -' + formatRupiah(trx.discount_total));
      L.push('*Total: ' + formatRupiah(a.total) + '*');
      if (a.tip > 0) {
        a.tips.forEach(function(t) { L.push('Tip ' + getBarberName(t.barber_id) + ': ' + formatRupiah(t.amount)); });
        L.push('*Total dibayar: ' + formatRupiah(a.gross) + '*');
      }
      if (a.dp > 0) L.push('DP booking (sudah dibayar): -' + formatRupiah(a.dp), '*Sisa dibayar: ' + formatRupiah(a.paid) + '*');
      if (a.cash) L.push('Tunai: ' + formatRupiah(trx.cash_received) + ' | Kembali: ' + formatRupiah(trx.change_amount));
      else L.push('Pembayaran: ' + trx.payment_method);
      var pt = receiptPoints(trx, cfg);
      if (pt) {
        L.push('------------------------');
        L.push('Poin didapat: +' + pt.earned.toLocaleString('id-ID') + (pt.redeemed > 0 ? ' | Ditukar: -' + pt.redeemed.toLocaleString('id-ID') : ''));
        L.push('*Total poin Anda: ' + pt.balance.toLocaleString('id-ID') + '*');
      }
      L.push('', cfg.footer || 'Terima kasih!');
      return L.join('\n');
    }

    function showReceiptModal(trx, items) {
      var cust = findCustomerAny(trx.customer_id);
      var custPhone = cust ? waPhone(cust.phone) : '';
      var waUrl = 'https://wa.me/' + custPhone + '?text=' + encodeURIComponent(receiptWaText(trx, items));
      APP_STATE.lastReceipt = { trx: trx, items: items };
      var html =
        '<div class="rc-wrap">' + buildReceiptHtml(trx, items) + '</div>' +
        '<div class="no-print" style="display:flex;flex-wrap:wrap;gap:8px;justify-content:flex-end;">' +
          '<a href="' + waUrl + '" target="_blank" rel="noopener" class="btn btn-wa btn-sm"><i data-lucide="message-circle" style="width:15px;height:15px;"></i> Kirim WhatsApp</a>' +
          '<button type="button" class="btn btn-primary btn-sm" onclick="printThermalReceipt()"><i data-lucide="printer" style="width:15px;height:15px;"></i> Cetak Struk</button>' +
          '<button type="button" class="btn btn-secondary btn-sm" onclick="closeModal()">Tutup</button>' +
        '</div>';
      openModal(html);
    }

    function printThermalReceipt() {
      var last = APP_STATE.lastReceipt;
      if (!last) return;
      var cfg = receiptSettings();
      var root = document.getElementById('receiptPrintRoot');
      if (!root) { root = document.createElement('div'); root.id = 'receiptPrintRoot'; document.body.appendChild(root); }
      root.innerHTML = buildReceiptHtml(last.trx, last.items, cfg);
      var widthMm = cfg.paper === '58' ? 58 : 80;
      var go = function() {
        // tinggi halaman mengikuti panjang struk, agar printer thermal tidak menggulung kertas kosong
        root.style.display = 'block'; root.style.position = 'absolute'; root.style.left = '-9999px'; root.style.width = widthMm + 'mm';
        var hMm = Math.ceil(root.scrollHeight * 25.4 / 96) + 6;
        root.removeAttribute('style');
        var st = document.getElementById('receiptPageStyle');
        if (!st) { st = document.createElement('style'); st.id = 'receiptPageStyle'; document.head.appendChild(st); }
        st.textContent = '@media print { @page { size: ' + widthMm + 'mm ' + Math.max(hMm, 60) + 'mm; margin: 0; } #receiptPrintRoot { width: ' + widthMm + 'mm; } }';
        document.body.classList.add('printing-receipt');
        window.print();
        setTimeout(function() { document.body.classList.remove('printing-receipt'); }, 500);
      };
      var img = root.querySelector('img');
      if (img && !img.complete) { img.onload = img.onerror = go; setTimeout(function() { if (!document.body.classList.contains('printing-receipt')) go(); }, 1500); }
      else go();
    }

    // uang tunai yang dikembalikan setelah shift ditutup tidak mengubah hitungan laci shift itu
    function voidShiftNote(trxId) {
      var t = APP_STATE.data.transactions.find(function(x) { return x.id === trxId; });
      if (!t || t.payment_method !== 'Tunai') return '';
      var ids = APP_STATE.data.transactionItems.filter(function(i) { return i.transaction_id === trxId; }).map(function(i) { return i.shift_id; });
      var closed = (APP_STATE.data.barberShifts || []).filter(function(x) { return x.closed_at && ids.indexOf(x.id) !== -1; }).map(function(x) { return getBarberName(x.barber_id); });
      return closed.length ? ' Perhatian: shift ' + closed.filter(function(n, i) { return closed.indexOf(n) === i; }).join(', ') + ' sudah ditutup, jadi hitungan laci kasnya tidak berubah. Catat uang yang dikembalikan ke pelanggan.' : '';
    }
    function confirmVoidTransaction(trxId, invoiceNo) {
      var role = APP_STATE.currentUser ? APP_STATE.currentUser.role : '';
      if (role !== 'owner' && role !== 'manager') {
        showToast('warning', 'Hanya Owner atau Manager yang memiliki izin untuk membatalkan (void) transaksi.');
        return;
      }
      Swal.fire({
        title: 'Batalkan (Void) Transaksi?',
        text: 'Transaksi ' + invoiceNo + ' akan dibatalkan. Stok produk, poin, dan jumlah kunjungan pelanggan dikembalikan otomatis.' + voidShiftNote(trxId),
        input: 'text',
        inputPlaceholder: 'Alasan pembatalan wajib diisi...',
        icon: 'warning',
        showCancelButton: true,
        confirmButtonColor: '#C2412F',
        confirmButtonText: 'Ya, Void Transaksi',
        inputValidator: function(value) {
          if (!value) {
            return 'Anda wajib mengisi alasan pembatalan transaksi!';
          }
        }
      }).then(function(res) {
        if (res.isConfirmed) {
          showLoading('Membatalkan transaksi...');
          google.script.run
            .withSuccessHandler(function(r) {
              APP_STATE.syncToast = r.message;
              refreshAllData(false);
            })
            .withFailureHandler(handleServerError)
            .voidTransaction(APP_STATE.authToken, trxId, res.value);
        }
      });
    }

    /* =========================================================================
       3. MODUL BOOKING (SINKRONISASI RESERVASI WEBSITE EKSTERNAL)
       ========================================================================= */
    var BOOKING_FILTERS = [
      { id: 'upcoming', label: 'Mendatang' },
      { id: 'today', label: 'Hari Ini' },
      { id: 'history', label: 'Riwayat' },
      { id: 'all', label: 'Semua' }
    ];
    var bookingFilter = 'upcoming';

    function setBookingFilter(f) {
      bookingFilter = f;
      renderBookingPage();
    }

    function bookingDayLabel(day, today) {
      var dt = new Date(day + 'T00:00:00Z');
      var diff = Math.round((dt - new Date(today + 'T00:00:00Z')) / 86400000);
      var names = ['Minggu', 'Senin', 'Selasa', 'Rabu', 'Kamis', 'Jumat', 'Sabtu'];
      var rel = diff === 0 ? 'Hari ini' : (diff === 1 ? 'Besok' : (diff === -1 ? 'Kemarin' : names[dt.getUTCDay()]));
      return { rel: rel, full: names[dt.getUTCDay()] + ', ' + shortDate(day) };
    }

    function renderBookingPage() {
      if (bookingNeedsHistory() && !historyReady(HISTORY_ALL)) return;
      var today = APP_STATE.data.serverDate;
      var closed = ['done', 'cancelled', 'skipped'];
      // booking lama yang belum dimuat tetap ikut dihitung di tab
      var olderCount = (APP_STATE.data.bookingsBefore || []).filter(aptInBranch).reduce(function(n, g) { return n + Number(g.n || 0); }, 0);
      var allBookings = APP_STATE.data.appointments.filter(function(a) { return a.type === 'booking' && aptInBranch(a); });
      var isHistory = function(a) { return String(a.appointment_date).slice(0, 10) < today || closed.indexOf(a.status) !== -1; };
      var bookings = allBookings.filter(function(a) {
        var d = String(a.appointment_date).slice(0, 10);
        if (bookingFilter === 'upcoming') return d >= today && closed.indexOf(a.status) === -1;
        if (bookingFilter === 'today') return d === today;
        if (bookingFilter === 'history') return isHistory(a);
        return true;
      });
      var key = function(a) { return String(a.appointment_date).slice(0, 10) + ' ' + String(a.appointment_time || ''); };
      var desc = bookingFilter === 'history' || bookingFilter === 'all';
      bookings.sort(function(a, b) { var x = key(a), y = key(b); return x < y ? (desc ? 1 : -1) : (x > y ? (desc ? -1 : 1) : 0); });
      var counts = {
        upcoming: allBookings.filter(function(a) { return String(a.appointment_date).slice(0, 10) >= today && closed.indexOf(a.status) === -1; }).length,
        today: allBookings.filter(function(a) { return String(a.appointment_date).slice(0, 10) === today; }).length,
        history: allBookings.filter(isHistory).length + olderCount,
        all: allBookings.length + olderCount
      };
      var pendingCount = allBookings.filter(function(a) { return a.status === 'pending' && String(a.appointment_date).slice(0, 10) >= today; }).length;
      var filterBar = BOOKING_FILTERS.map(function(f) {
        return '<button type="button" class="bk-tab' + (bookingFilter === f.id ? ' active' : '') + '" onclick="setBookingFilter(\'' + f.id + '\')">' +
          f.label + ' <span>' + counts[f.id] + '</span></button>';
      }).join('');
      var emptyMsg = { upcoming: 'Tidak ada booking mendatang.', today: 'Tidak ada booking untuk hari ini.', history: 'Belum ada riwayat booking.', all: 'Belum ada data booking.' }[bookingFilter];
      var multiBranch = getActiveBranches().length > 1;
      var role = APP_STATE.currentUser.role;
      var canDp = ['owner', 'manager', 'admin'].indexOf(role) !== -1;
      var dpCfg = dpSettings();

      var itemHtml = function(b) {
        var cust = findCustomerAny(b.customer_id);
        var waMsg = 'Halo ' + (cust ? cust.name : 'Kak') + ', konfirmasi jadwal booking di *' +
          (APP_STATE.data.settings.shop_name || 'BarberSync Pro') + '*:\n' +
          'Tanggal: ' + b.appointment_date + ' pukul ' + b.appointment_time + '\n' +
          'Layanan: ' + getServiceName(b.service_id) + '\n' +
          (b.price != null && b.price !== '' ? 'Harga booking: ' + formatRupiah(b.price) + '\n' : '') +
          'Barber: ' + getBarberName(b.barber_id) + '\n' +
          (multiBranch && b.branch_id ? 'Cabang: ' + getBranchName(b.branch_id) + '\n' : '') +
          (b.dp_status === 'unpaid' ? '\nMohon bayar DP ' + formatRupiah(b.dp_amount) + ' sebelum pukul ' + dpDueTime(b) + ' WIB agar jadwal tidak batal otomatis.\n' +
            (dpCfg.payment_info ? 'Pembayaran: ' + dpCfg.payment_info + '\n' : '') + 'Setelah membayar, kirim bukti ke chat ini ya.\n' : '') +
          (b.dp_status === 'paid' ? 'DP ' + formatRupiah(b.dp_amount) + ' sudah kami terima (dipotong dari tagihan).\n' : '') +
          'Kami tunggu kedatangannya!';
        var waLink = 'https://wa.me/' + (cust ? waPhone(cust.phone) : '') + '?text=' + encodeURIComponent(waMsg);
        var badgeCls = b.status === 'confirmed' ? 'badge-green' : (b.status === 'done' ? 'badge-blue' : (b.status === 'cancelled' || b.status === 'skipped' ? 'badge-red' : 'badge-amber'));
        var isActionable = closed.indexOf(b.status) === -1;
        var isToday = String(b.appointment_date).slice(0, 10) === today;
        var meta = [
          '<span><i data-lucide="scissors"></i>' + escapeHtml(getBarberName(b.barber_id)) + '</span>',
          (multiBranch && b.branch_id ? '<span><i data-lucide="map-pin"></i>' + escapeHtml(getBranchName(b.branch_id)) + '</span>' : ''),
          (b.source === 'website' ? '<span><i data-lucide="globe"></i>Website</span>' : ''),
          dpBadgeHtml(b)
        ].join('');
        var dpUnpaid = b.dp_status === 'unpaid' && isActionable;
        var dpPaid = b.dp_status === 'paid' && isActionable;
        var acts =
          (isActionable ? '<button type="button" class="btn btn-primary btn-sm" onclick="checkoutFromBooking(\'' + b.id + '\')"><i data-lucide="shopping-bag" style="width:14px;height:14px;"></i> Bayar</button>' : '') +
          (dpUnpaid && canDp ? '<button type="button" class="btn btn-soft btn-sm" onclick="openDpConfirmModal(\'' + b.id + '\')"><i data-lucide="wallet" style="width:14px;height:14px;"></i> DP Diterima</button>' : '') +
          (isActionable && !dpUnpaid && b.status === 'pending' ? '<button type="button" class="btn btn-soft btn-sm" onclick="changeAptStatus(\'' + b.id + '\', \'confirmed\')"><i data-lucide="check" style="width:14px;height:14px;"></i> Konfirmasi</button>' : '') +
          (isActionable && isToday && b.status !== 'waiting' && b.status !== 'in_progress' ? '<button type="button" class="btn btn-soft btn-sm" onclick="moveBookingToQueue(\'' + b.id + '\')"><span class="bk-lbl">Masuk </span>Antrean</button>' : '') +
          (isActionable ? '<button type="button" class="btn btn-secondary btn-sm bk-ic" title="Ubah jadwal" onclick="openRescheduleModal(\'' + b.id + '\')"><i data-lucide="calendar-clock" style="width:14px;height:14px;"></i><span class="bk-lbl"> Ubah</span></button>' : '') +
          '<a href="' + waLink + '" target="_blank" rel="noopener" class="btn btn-wa btn-sm bk-ic" title="Kirim konfirmasi WA"><i data-lucide="message-circle" style="width:14px;height:14px;"></i><span class="bk-lbl"> WA</span></a>' +
          (isActionable ? '<button type="button" class="btn btn-secondary btn-sm bk-ic" title="Batalkan booking" onclick="' +
            (dpPaid && canDp ? 'openDpCloseModal(\'' + b.id + '\')' : 'changeAptStatus(\'' + b.id + '\', \'cancelled\')') +
            '"><i data-lucide="x" style="width:14px;height:14px;"></i><span class="bk-lbl"> Batal</span></button>' : '');
        return '<div class="bk-item' + (isActionable ? '' : ' closed') + (b.status === 'pending' ? ' pending' : '') + '">' +
          '<div class="bk-time"><b>' + escapeHtml(b.appointment_time || '-') + '</b><span>' + escapeHtml(b.queue_number || '') + '</span></div>' +
          '<div class="bk-body">' +
            '<div class="bk-top"><div class="bk-name">' + escapeHtml(getCustomerName(b.customer_id)) + '</div>' +
              '<span class="badge ' + badgeCls + '">' + escapeHtml(BOOKING_STATUS_LABEL[b.status] || b.status) + '</span></div>' +
            '<div class="bk-svc">' + escapeHtml(getServiceName(b.service_id)) +
              (b.price != null && b.price !== '' ? ' <b>' + formatRupiah(b.price) + '</b>' : '') +
              (b.duration_minutes ? ' &middot; ' + b.duration_minutes + ' mnt' : '') + '</div>' +
            '<div class="bk-meta">' + meta + '</div>' +
            (b.notes ? '<div class="bk-note"><i data-lucide="sticky-note"></i>' + escapeHtml(b.notes) + '</div>' : '') +
            '<div class="bk-acts">' + acts + '</div>' +
          '</div>' +
        '</div>';
      };

      // kelompokkan per tanggal
      var groups = [], cur = null;
      bookings.forEach(function(b) {
        var day = String(b.appointment_date).slice(0, 10);
        if (!cur || cur.day !== day) { cur = { day: day, items: [] }; groups.push(cur); }
        cur.items.push(b);
      });
      var listHtml = groups.map(function(g) {
        var lb = bookingDayLabel(g.day, today);
        return '<div class="bk-group">' +
          '<div class="bk-day"><b>' + escapeHtml(lb.rel) + '</b><span>' + escapeHtml(lb.rel === lb.full.split(',')[0] ? shortDate(g.day) : lb.full) + '</span><em>' + g.items.length + ' booking</em></div>' +
          g.items.map(itemHtml).join('') +
        '</div>';
      }).join('');

      var html =
        '<div class="card">' +
          '<div class="bk-head">' +
            '<div>' +
              '<h3 style="font-size:1.05rem;font-weight:800;">Daftar Reservasi Booking</h3>' +
              '<p style="font-size:0.8rem;color:var(--text-muted);">Booking dari website pelanggan dan yang ditambahkan staf' + (pendingCount ? ' &middot; <b style="color:#8A5A12;">' + pendingCount + ' menunggu konfirmasi</b>' : '') + '</p>' +
            '</div>' +
            '<div class="bk-head-acts">' +
              '<button type="button" class="btn btn-primary btn-sm" onclick="openBookingModal()"><i data-lucide="plus" style="width:14px;height:14px;"></i> Tambah Booking</button>' +
              (role === 'owner' ? '<button type="button" class="btn btn-secondary btn-sm" onclick="openDpSettingsModal()" title="Atur uang muka (DP) booking online"><i data-lucide="wallet" style="width:14px;height:14px;"></i> DP<span class="bk-lbl"> ' + (dpCfg.enabled ? 'Aktif' : 'Mati') + '</span></button>' : '') +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="copyBookingLink()" title="Salin link booking untuk pelanggan"><i data-lucide="link" style="width:14px;height:14px;"></i> Link<span class="bk-lbl"> Pelanggan</span></button>' +
              '<button type="button" class="btn btn-secondary btn-sm bk-icon-btn" onclick="refreshAllData()" title="Muat ulang"><i data-lucide="refresh-cw" style="width:14px;height:14px;"></i></button>' +
            '</div>' +
          '</div>' +
          '<div class="bk-tabs">' + filterBar + '</div>' +
          (listHtml || '<div class="bk-empty"><i data-lucide="calendar-x"></i><div>' + emptyMsg + '</div></div>') +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;
    }

    /* ---- Booking: uang muka (DP) ---- */
    function dpSettings() {
      var st = APP_STATE.data.settings || {};
      var num = function(k, d) { var v = String(st[k] == null ? '' : st[k]).trim(); return /^[0-9]+(\.[0-9]+)?$/.test(v) ? Number(v) : d; };
      return {
        enabled: st.dp_enabled === 'true',
        amount: num('dp_amount', 20000),
        high_price: num('dp_high_price', 100000),
        high_percent: Math.min(num('dp_high_percent', 50), 100),
        hold_minutes: Math.max(num('dp_hold_minutes', 30), 5),
        payment_info: st.dp_payment_info || ''
      };
    }
    function dpForPrice(price, cfg) {
      cfg = cfg || dpSettings();
      if (!cfg.enabled || !(price > 0)) return 0;
      var v = cfg.high_price > 0 && cfg.high_percent > 0 && price >= cfg.high_price
        ? Math.ceil(price * cfg.high_percent / 100 / 1000) * 1000 : cfg.amount;
      return Math.max(0, Math.min(v, price));
    }
    function dpDueTime(b) {
      if (!b.dp_due_at) return '-';
      try { return new Date(b.dp_due_at).toLocaleTimeString('id-ID', { hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'Asia/Jakarta' }).replace('.', ':'); }
      catch (e) { return '-'; }
    }
    function dpBadgeHtml(b) {
      var st = b.dp_status || 'none';
      if (st === 'none') return '';
      var amt = formatRupiah(b.dp_amount);
      var map = {
        unpaid: ['due', 'DP ' + amt + ' belum dibayar' + (b.status === 'pending' ? ' · s/d ' + dpDueTime(b) : '')],
        paid: ['ok', 'DP ' + amt + ' diterima' + (b.dp_method ? ' (' + b.dp_method + ')' : '')],
        used: ['ok', 'DP ' + amt + ' terpakai'],
        waived: ['muted', 'Tanpa DP'],
        forfeited: ['lost', 'DP ' + amt + ' hangus'],
        refunded: ['muted', 'DP ' + amt + ' dikembalikan']
      }[st];
      return map ? '<span class="bk-dp ' + map[0] + '"><i data-lucide="wallet"></i>' + escapeHtml(map[1]) + '</span>' : '';
    }
    function runBookingDp(aptId, action, method, loadingText) {
      closeModal();
      showLoading(loadingText || 'Menyimpan...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message || 'Tersimpan.'); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .updateBookingDp(APP_STATE.authToken, aptId, action, method);
    }
    function dpAptHead(b) {
      return '<div style="background:#F5F7FB;border:1px solid var(--border);border-radius:var(--radius-sm);padding:10px 12px;margin-bottom:14px;font-size:0.85rem;line-height:1.6;">' +
        '<div><b>' + escapeHtml(getCustomerName(b.customer_id)) + '</b> &middot; ' + escapeHtml(b.queue_number || '') + '</div>' +
        '<div>' + escapeHtml(getServiceName(b.service_id)) + ' &middot; ' + escapeHtml(String(b.appointment_date).slice(0, 10)) + ' ' + escapeHtml(b.appointment_time || '') + '</div>' +
        '<div>DP: <b>' + formatRupiah(b.dp_amount) + '</b></div>' +
      '</div>';
    }
    function openDpConfirmModal(aptId) {
      var b = APP_STATE.data.appointments.find(function(a) { return a.id === aptId; });
      if (!b) return;
      var btn = function(m, icon, note) {
        return '<button type="button" class="btn btn-secondary dp-pick" onclick="runBookingDp(\'' + b.id + '\', \'paid\', \'' + m + '\', \'Mencatat DP...\')">' +
          '<i data-lucide="' + icon + '"></i><span><b>' + m + '</b><small>' + note + '</small></span></button>';
      };
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:6px;">Konfirmasi DP Diterima</h3>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin-bottom:12px;">Pastikan uangnya sudah masuk (cek mutasi rekening/QRIS atau terima tunai) sebelum menekan tombol.</p>' +
        dpAptHead(b) +
        '<div class="dp-picks">' +
          btn('Transfer', 'landmark', 'Masuk rekening toko') +
          btn('QRIS', 'qr-code', 'Masuk QRIS toko') +
          btn('Tunai', 'banknote', 'Masuk laci kas shift Anda') +
        '</div>' +
        '<div style="display:flex;gap:8px;justify-content:space-between;margin-top:14px;flex-wrap:wrap;">' +
          '<button type="button" class="btn btn-soft btn-sm" onclick="runBookingDp(\'' + b.id + '\', \'waive\', \'\', \'Mengonfirmasi...\')">Konfirmasi tanpa DP</button>' +
          '<button type="button" class="btn btn-secondary btn-sm" onclick="closeModal()">Tutup</button>' +
        '</div>');
    }
    function openDpCloseModal(aptId) {
      var b = APP_STATE.data.appointments.find(function(a) { return a.id === aptId; });
      if (!b) return;
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:6px;">Batalkan Booking ber-DP</h3>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin-bottom:12px;">Booking ini sudah dibayar DP. Pilih yang terjadi pada DP-nya.</p>' +
        dpAptHead(b) +
        '<div class="dp-picks">' +
          '<button type="button" class="btn btn-secondary dp-pick" onclick="runBookingDp(\'' + b.id + '\', \'refund\', \'\', \'Membatalkan...\')">' +
            '<i data-lucide="undo-2"></i><span><b>Batal, DP dikembalikan</b><small>Pelanggan membatalkan jauh hari / toko yang membatalkan' + (b.dp_method === 'Tunai' ? '. Uang diambil dari laci kas shift Anda' : '') + '</small></span></button>' +
          '<button type="button" class="btn btn-secondary dp-pick" onclick="runBookingDp(\'' + b.id + '\', \'forfeit\', \'\', \'Menyimpan...\')">' +
            '<i data-lucide="user-x"></i><span><b>Tidak datang, DP hangus</b><small>Pelanggan tidak datang atau batal mendadak</small></span></button>' +
        '</div>' +
        '<p style="font-size:0.75rem;color:var(--text-muted);margin-top:12px;">Ingin pindah jadwal saja? Tutup jendela ini dan pilih <b>Ubah Jadwal</b> — DP tetap tersimpan.</p>' +
        '<div style="display:flex;justify-content:flex-end;margin-top:10px;"><button type="button" class="btn btn-secondary btn-sm" onclick="closeModal()">Tutup</button></div>');
    }
    // Tidak ada nomor WhatsApp toko maupun cabang aktif: tombol WhatsApp di halaman booking tidak muncul
    function dpWaMissing() {
      var d = APP_STATE.data || {}, s = d.settings || {};
      var digits = function(v) { return String(v || '').replace(/[^0-9]/g, '').length >= 9; };
      return !digits(s.shop_phone) && !(d.branches || []).some(function(b) { return b.is_active !== false && digits(b.phone); });
    }

    function openDpSettingsModal() {
      var c = dpSettings();
      var holdOpts = [15, 30, 60, 120].map(function(m) {
        return '<option value="' + m + '"' + (c.hold_minutes === m ? ' selected' : '') + '>' + (m < 60 ? m + ' menit' : (m / 60) + ' jam') + '</option>';
      }).join('');
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:6px;">Uang Muka (DP) Booking Online</h3>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin-bottom:14px;">Pelanggan yang booking lewat link wajib membayar DP. DP dipotong dari tagihan saat pelanggan datang.</p>' +
        (dpWaMissing() ? '<div class="dp-warn"><i data-lucide="alert-triangle"></i><span>Nomor WhatsApp toko belum diisi, jadi pelanggan tidak bisa mengirim bukti DP lewat tombol WhatsApp. Isi di <b>Pengaturan Toko → Nomor WhatsApp Toko</b> (atau nomor telepon tiap cabang).</span></div>' : '') +
        '<form onsubmit="submitDpSettings(event)">' +
          '<label class="dp-switch"><input type="checkbox" id="dpOn"' + (c.enabled ? ' checked' : '') + ' onchange="updateDpPreview()"><span><b>Wajibkan DP untuk booking online</b><small>Matikan kapan saja; booking yang sudah ada tidak berubah.</small></span></label>' +
          '<div id="dpFields">' +
            '<div class="form-group"><label class="form-label">Nominal DP (Rp)</label><input type="number" id="dpAmount" class="form-control" min="1000" step="1000" inputmode="numeric" value="' + c.amount + '" oninput="updateDpPreview()" required></div>' +
            '<label class="dp-switch"><input type="checkbox" id="dpHighOn"' + (c.high_price > 0 ? ' checked' : '') + ' onchange="updateDpPreview()"><span><b>Layanan mahal pakai persen</b><small>Untuk layanan dengan harga tertentu ke atas.</small></span></label>' +
            '<div class="grid-2" id="dpHighWrap">' +
              '<div class="form-group"><label class="form-label">Harga mulai (Rp)</label><input type="number" id="dpHighPrice" class="form-control" min="1000" step="1000" inputmode="numeric" value="' + (c.high_price > 0 ? c.high_price : 100000) + '" oninput="updateDpPreview()"></div>' +
              '<div class="form-group"><label class="form-label">DP (%)</label><input type="number" id="dpHighPct" class="form-control" min="1" max="100" inputmode="numeric" value="' + c.high_percent + '" oninput="updateDpPreview()"></div>' +
            '</div>' +
            '<div class="form-group"><label class="form-label">Batas waktu bayar DP</label><select id="dpHold" class="form-control">' + holdOpts + '</select>' +
              '<div style="font-size:0.75rem;color:var(--text-muted);margin-top:4px;">Lewat batas ini, booking batal otomatis dan jamnya terbuka lagi.</div></div>' +
            '<div class="form-group"><label class="form-label">Cara pembayaran (ditampilkan ke pelanggan)</label><textarea id="dpPayInfo" class="form-control" rows="3" maxlength="300" placeholder="Contoh: Transfer BCA 1234567890 a.n. Nama Pemilik">' + escapeHtml(c.payment_info) + '</textarea></div>' +
            '<div id="dpPreview" class="dp-preview"></div>' +
          '</div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;margin-top:12px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan</button>' +
          '</div>' +
        '</form>');
      updateDpPreview();
    }
    function readDpForm() {
      var high = document.getElementById('dpHighOn').checked;
      return {
        enabled: document.getElementById('dpOn').checked,
        amount: Math.max(0, Math.round(Number(document.getElementById('dpAmount').value || 0))),
        high_price: high ? Math.max(0, Math.round(Number(document.getElementById('dpHighPrice').value || 0))) : 0,
        high_percent: Math.min(100, Math.max(0, Math.round(Number(document.getElementById('dpHighPct').value || 0)))),
        hold_minutes: Number(document.getElementById('dpHold').value || 30),
        payment_info: document.getElementById('dpPayInfo').value.trim()
      };
    }
    function updateDpPreview() {
      if (!document.getElementById('dpOn')) return;
      var f = readDpForm();
      document.getElementById('dpFields').style.opacity = f.enabled ? '1' : '.5';
      document.getElementById('dpHighWrap').style.display = document.getElementById('dpHighOn').checked ? '' : 'none';
      var svcs = (APP_STATE.data.services || []).filter(function(x) { return x.is_active; }).slice(0, 5);
      var cfg = Object.assign({}, f, { enabled: true });
      var rows = svcs.map(function(x) {
        var price = Number(x.booking_price != null && x.booking_price !== '' ? x.booking_price : x.price);
        return '<div><span>' + escapeHtml(x.name) + ' (' + formatRupiah(price) + ')</span><b>' + formatRupiah(dpForPrice(price, cfg)) + '</b></div>';
      }).join('');
      document.getElementById('dpPreview').innerHTML = rows ? '<div class="dp-preview-t">Contoh DP per layanan</div>' + rows : '';
    }
    function submitDpSettings(event) {
      event.preventDefault();
      var f = readDpForm();
      if (f.enabled && f.amount < 1000) { showToast('warning', 'Nominal DP minimal Rp1.000.'); return; }
      if (f.enabled && f.high_price > 0 && (f.high_percent < 1 || f.high_percent > 100)) { showToast('warning', 'Persen DP harus 1–100.'); return; }
      var payload = {
        dp_enabled: f.enabled ? 'true' : 'false',
        dp_amount: String(f.amount),
        dp_high_price: String(f.high_price),
        dp_high_percent: String(f.high_percent || 50),
        dp_hold_minutes: String(f.hold_minutes),
        dp_payment_info: f.payment_info
      };
      closeModal();
      showLoading('Menyimpan pengaturan DP...');
      google.script.run
        .withSuccessHandler(function() {
          showToast('success', f.enabled ? 'DP booking online aktif.' : 'DP booking online dimatikan.');
          refreshAllData(false);
        })
        .withFailureHandler(handleServerError)
        .saveShopSettings(APP_STATE.authToken, payload);
    }

    /* ---- Booking: tambah manual oleh staf & link booking pelanggan ---- */
    function statusLabel(v) {
      var m = { available: 'Tersedia', busy: 'Sibuk', off: 'Libur', active: 'Aktif', inactive: 'Nonaktif', suspended: 'Ditangguhkan' };
      return m[v] || BOOKING_STATUS_LABEL[v] || v || '';
    }
    var BOOKING_STATUS_LABEL = { pending: 'Menunggu Konfirmasi', confirmed: 'Terkonfirmasi', waiting: 'Masuk Antrean', in_progress: 'Dilayani', done: 'Selesai', cancelled: 'Dibatalkan', skipped: 'Dilewati' };

    // Alamat toko (slug) milik pengguna yang sedang masuk, untuk link booking pelanggan.
    function loadMyTenantSlug(cb) {
      if (APP_STATE.tenantSlug) { if (cb) cb(APP_STATE.tenantSlug); return; }
      google.script.run
        .withSuccessHandler(function(res) {
          if (res && res.found && res.slug) APP_STATE.tenantSlug = res.slug;
          if (cb) cb(APP_STATE.tenantSlug || null);
        })
        .withFailureHandler(function() { if (cb) cb(null); })
        .getMyTenantInfo();
    }

    function copyBookingLink() {
      var share = function(link) {
        var done = function() { showToast('success', 'Link booking disalin: ' + link); };
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(link).then(done, function() { window.prompt('Salin link booking pelanggan:', link); });
        } else {
          window.prompt('Salin link booking pelanggan:', link);
        }
      };
      if (APP_STATE.tenantSlug) { share(bookingLinkFor(APP_STATE.tenantSlug)); return; }
      loadMyTenantSlug(function(slug) {
        if (slug) share(bookingLinkFor(slug));
        else showToast('error', 'Gagal mengambil alamat toko. Periksa koneksi lalu coba lagi.');
      });
    }

    function openBookingModal() {
      var d = APP_STATE.data;
      var custOpts = '<option value="__new__">+ Pelanggan baru</option>' + d.customers.map(function(c) {
        return '<option value="' + c.id + '">' + escapeHtml(c.name) + ' (' + escapeHtml(c.phone) + ')</option>';
      }).join('');
      var brbOpts = d.barbers.some(function(b) { return (b.staff_role || 'barber') !== 'cashier'; }) ? 'ok' : '';
      var srvOpts = d.services.filter(function(s) { return s.is_active; }).map(function(s) {
        return '<option value="' + s.id + '">' + escapeHtml(s.name) + ' (' + formatRupiah(s.booking_price != null && s.booking_price !== '' ? s.booking_price : s.price) + ', ' + (s.booking_duration_minutes != null && s.booking_duration_minutes !== '' ? s.booking_duration_minutes : s.duration_minutes) + ' mnt)</option>';
      }).join('');
      if (!brbOpts || !srvOpts) {
        showToast('warning', 'Tambahkan minimal 1 barber (menu Staff) dan 1 layanan aktif terlebih dahulu.');
        return;
      }
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">Tambah Booking Baru</h3>' +
        '<form onsubmit="submitBookingForm(event)">' +
          '<div class="form-group"><label class="form-label">Pelanggan</label><select id="bkCust" class="form-control" onchange="onBookingCustChange()" required>' + custOpts + '</select></div>' +
          '<div id="bkNewWrap">' +
            '<div class="form-group"><label class="form-label">Nama Pelanggan Baru</label><input type="text" id="bkNewName" class="form-control" placeholder="Nama lengkap"></div>' +
            '<div class="form-group"><label class="form-label">Nomor WhatsApp</label><input type="tel" id="bkNewPhone" class="form-control" placeholder="08xxxxxxxxxx"></div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">Layanan</label><select id="bkSrv" class="form-control" onchange="loadBookingSlots()" required>' + srvOpts + '</select></div>' +
          '<div class="form-group"><label class="form-label">Tanggal</label><input type="date" id="bkDate" class="form-control" min="' + d.serverDate + '" value="' + d.serverDate + '" onchange="fillBookingBarbers(); loadBookingSlots()" required></div>' +
          '<div class="form-group"><label class="form-label">Barber</label><select id="bkBrb" class="form-control" onchange="loadBookingSlots()" required></select>' +
            '<div id="bkBrbInfo" style="font-size:0.75rem;color:var(--text-muted);margin-top:4px;"></div></div>' +
          '<div class="form-group"><label class="form-label">Jam</label><select id="bkTime" class="form-control" required><option value="">Memuat jam tersedia...</option></select>' +
            '<div id="bkTimeInfo" style="font-size:0.75rem;color:var(--text-muted);margin-top:4px;">Hanya jam yang sesuai slot jadwal barber dan belum terisi yang bisa dipilih.</div></div>' +
          '<div class="form-group"><label class="form-label">Catatan (Opsional)</label><input type="text" id="bkNotes" class="form-control" placeholder="Permintaan model potongan..."></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Booking</button>' +
          '</div>' +
        '</form>';
      openModal(html);
      fillBookingBarbers();
      loadBookingSlots();
    }

    // Pindah jadwal booking (tanggal/barber/jam); DP dan data lain tetap.
    function openRescheduleModal(aptId) {
      var d = APP_STATE.data;
      var b = d.appointments.find(function(a) { return a.id === aptId; });
      if (!b) return;
      var day = String(b.appointment_date).slice(0, 10);
      if (day < d.serverDate) day = d.serverDate;
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:6px;">Ubah Jadwal Booking</h3>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin-bottom:12px;">' + escapeHtml(getCustomerName(b.customer_id)) + ' &middot; ' + escapeHtml(b.queue_number || '') +
          ' &middot; sekarang ' + escapeHtml(String(b.appointment_date).slice(0, 10)) + ' ' + escapeHtml(b.appointment_time || '') +
          (b.dp_status === 'paid' ? '<br>DP ' + formatRupiah(b.dp_amount) + ' tetap tersimpan.' : '') + '</p>' +
        '<form onsubmit="submitReschedule(event, \'' + b.id + '\')">' +
          '<div class="form-group"><label class="form-label">Layanan</label><select id="bkSrv" class="form-control" disabled><option value="' + escapeHtml(b.service_id) + '">' + escapeHtml(getServiceName(b.service_id)) + '</option></select></div>' +
          '<div class="form-group"><label class="form-label">Tanggal baru</label><input type="date" id="bkDate" class="form-control" min="' + d.serverDate + '" value="' + day + '" onchange="fillBookingBarbers(); loadBookingSlots()" required></div>' +
          '<div class="form-group"><label class="form-label">Barber</label><select id="bkBrb" class="form-control" onchange="loadBookingSlots()" required></select>' +
            '<div id="bkBrbInfo" style="font-size:0.75rem;color:var(--text-muted);margin-top:4px;"></div></div>' +
          '<div class="form-group"><label class="form-label">Jam baru</label><select id="bkTime" class="form-control" required><option value="">Memuat jam tersedia...</option></select>' +
            '<div id="bkTimeInfo" style="font-size:0.75rem;color:var(--text-muted);margin-top:4px;"></div></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Jadwal</button>' +
          '</div>' +
        '</form>');
      fillBookingBarbers();
      var sel = document.getElementById('bkBrb');
      var opt = sel && Array.prototype.find.call(sel.options, function(o) { return o.value === b.barber_id && !o.disabled; });
      if (opt) sel.value = b.barber_id;
      loadBookingSlots();
    }
    function submitReschedule(event, aptId) {
      event.preventDefault();
      var b = APP_STATE.data.appointments.find(function(a) { return a.id === aptId; });
      if (!b) return;
      var payload = {
        id: b.id, type: 'booking', customer_id: b.customer_id, service_id: b.service_id,
        barber_id: document.getElementById('bkBrb').value,
        appointment_date: document.getElementById('bkDate').value,
        appointment_time: document.getElementById('bkTime').value,
        status: b.status, notes: b.notes || ''
      };
      if (!payload.barber_id || !payload.appointment_time) { showToast('warning', 'Pilih barber dan jam baru.'); return; }
      closeModal();
      showLoading('Menyimpan jadwal...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message || 'Jadwal diperbarui.'); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveAppointment(APP_STATE.authToken, payload);
    }

    // Pilihan barber di form booking mengikuti jadwal kerja pada tanggal terpilih (dan filter cabang).
    function fillBookingBarbers() {
      var sel = document.getElementById('bkBrb');
      var dateEl = document.getElementById('bkDate');
      if (!sel || !dateEl) return;
      var date = dateEl.value || APP_STATE.data.serverDate;
      var prev = sel.value;
      var f = activeBranchFilter();
      var multi = getActiveBranches().length > 1;
      var list = (APP_STATE.data.barbers || []).filter(function(b) {
        if ((b.staff_role || 'barber') === 'cashier' || b.status === 'off') return false;
        var br = barberBranchOn(b.id, date);
        return !f || !br || br === f;
      }).map(function(b) {
        var sch = staffScheduleOn(b, date) || { working: true };
        return { b: b, sch: sch, br: barberBranchOn(b.id, date) };
      });
      list.sort(function(x, y) { return (x.sch.working ? 0 : 1) - (y.sch.working ? 0 : 1) || String(x.b.name).localeCompare(String(y.b.name)); });
      var working = list.filter(function(x) { return x.sch.working; });
      sel.innerHTML = list.map(function(x) {
        var lbl = x.b.name + (x.sch.working
          ? ' · ' + x.sch.start + '–' + x.sch.end + (multi && x.br ? ' · ' + getBranchName(x.br) : '')
          : ' — ' + (x.sch.off || 'Libur'));
        return '<option value="' + x.b.id + '"' + (x.sch.working ? '' : ' disabled') + '>' + escapeHtml(lbl) + '</option>';
      }).join('') || '<option value="">Tidak ada barber</option>';
      var keep = working.some(function(x) { return x.b.id === prev; });
      sel.value = keep ? prev : (working[0] ? working[0].b.id : '');
      var info = document.getElementById('bkBrbInfo');
      if (info) info.textContent = working.length
        ? working.length + ' barber bertugas pada tanggal ini' + (f ? ' di ' + getBranchName(f) : '') + '. Barber yang libur tidak bisa dipilih.'
        : 'Tidak ada barber yang bertugas pada tanggal ini. Pilih tanggal lain.';
    }

    var bookingSlotReq = 0;
    function loadBookingSlots() {
      var sel = document.getElementById('bkTime');
      var info = document.getElementById('bkTimeInfo');
      if (!sel) return;
      var brb = document.getElementById('bkBrb').value;
      var srv = document.getElementById('bkSrv').value;
      var date = document.getElementById('bkDate').value;
      sel.innerHTML = '<option value="">Memuat jam tersedia...</option>';
      sel.disabled = true;
      if (!brb || !srv || !date) {
        sel.innerHTML = '<option value="">Pilih barber, layanan & tanggal</option>';
        return;
      }
      var my = ++bookingSlotReq;
      google.script.run
        .withSuccessHandler(function(slots) {
          if (my !== bookingSlotReq || !document.getElementById('bkTime')) return;
          slots = slots || [];
          var free = slots.filter(function(x) { return x.ok; });
          if (!slots.length) {
            sel.innerHTML = '<option value="">Barber tidak bekerja di tanggal ini</option>';
            info.textContent = 'Pilih tanggal lain, atau atur jadwal/slot barber di menu Jadwal Kerja.';
            return;
          }
          if (!free.length) {
            sel.innerHTML = '<option value="">Semua jam sudah terisi</option>';
            info.textContent = 'Tidak ada jam kosong untuk layanan ini (bentrok, kuota penuh, atau jam sudah lewat).';
            return;
          }
          sel.innerHTML = slots.map(function(x) {
            return '<option value="' + escapeHtml(x.t) + '"' + (x.ok ? '' : ' disabled') + '>' + escapeHtml(x.t) + (x.ok ? '' : ' - terisi') + '</option>';
          }).join('');
          sel.value = free[0].t;
          sel.disabled = false;
          info.textContent = free.length + ' jam tersedia. Jam yang terisi atau sudah lewat tidak bisa dipilih.';
        })
        .withFailureHandler(function(err) {
          if (my !== bookingSlotReq || !document.getElementById('bkTime')) return;
          sel.innerHTML = '<option value="">Gagal memuat jam</option>';
          info.textContent = (err && err.message) || 'Gagal memuat jam tersedia.';
        })
        .getBarberSlots(APP_STATE.authToken, brb, date, srv);
    }

    function onBookingCustChange() {
      var isNew = document.getElementById('bkCust').value === '__new__';
      document.getElementById('bkNewWrap').style.display = isNew ? 'block' : 'none';
    }

    function submitBookingForm(event) {
      event.preventDefault();
      var custVal = document.getElementById('bkCust').value;
      var newName = (document.getElementById('bkNewName').value || '').trim();
      var newPhone = (document.getElementById('bkNewPhone').value || '').trim();
      if (custVal === '__new__' && (!newName || !newPhone)) {
        showToast('warning', 'Nama dan nomor WhatsApp pelanggan baru wajib diisi.');
        return;
      }
      var base = {
        type: 'booking',
        barber_id: document.getElementById('bkBrb').value,
        service_id: document.getElementById('bkSrv').value,
        appointment_date: document.getElementById('bkDate').value,
        appointment_time: document.getElementById('bkTime').value,
        status: 'confirmed',
        notes: document.getElementById('bkNotes').value
      };
      var saveApt = function(customerId) {
        base.customer_id = customerId;
        google.script.run
          .withSuccessHandler(function(r) { hideLoading(); showToast('success', r.message); refreshAllData(false); })
          .withFailureHandler(handleServerError)
          .saveAppointment(APP_STATE.authToken, base);
      };
      var begin = function() { closeModal(); showLoading('Menyimpan booking...'); };
      if (custVal === '__new__') {
        checkCustomerDuplicate(newName, newPhone, '', function(c) { begin(); saveApt(c.id); }, function() {
          begin();
          google.script.run
            .withSuccessHandler(function(r) { saveApt(r.id); })
            .withFailureHandler(handleServerError)
            .saveCustomer(APP_STATE.authToken, { name: newName, phone: newPhone, favorite_barber_id: '', hair_notes: '' });
        });
      } else {
        begin();
        saveApt(custVal);
      }
    }

    function moveBookingToQueue(aptId) {
      var apt = APP_STATE.data.appointments.find(function(a) { return a.id === aptId; });
      if (apt && String(apt.appointment_date).slice(0, 10) !== APP_STATE.data.serverDate) {
        showToast('warning', 'Booking ini dijadwalkan ' + apt.appointment_date + '. Hanya booking hari ini yang bisa dimasukkan ke antrean.');
        return;
      }
      changeAptStatus(aptId, 'waiting');
    }

    function checkoutFromBooking(aptId, replace) {
      var apt = APP_STATE.data.appointments.find(function(a) { return a.id === aptId; });
      if (!apt) return;
      if (APP_STATE.pos.cart.length && APP_STATE.pos.linkedAppointmentId !== apt.id && !replace) {
        Swal.fire({ icon: 'warning', title: 'Keranjang masih berisi', text: 'Ada ' + APP_STATE.pos.cart.length + ' item yang belum dibayar. Ganti dengan booking ' + getCustomerName(apt.customer_id) + '?',
          showCancelButton: true, confirmButtonText: 'Ganti keranjang', cancelButtonText: 'Batal', confirmButtonColor: '#1D4FCB'
        }).then(function(res) { if (res.isConfirmed) checkoutFromBooking(aptId, true); });
        return;
      }
      var srv = APP_STATE.data.services.find(function(s) { return s.id === apt.service_id; });

      resetPos();
      APP_STATE.pos.selectedCustomerId = apt.customer_id || '';
      APP_STATE.pos.linkedAppointmentId = apt.id;
      if (srv) {
        APP_STATE.pos.cart.push(Object.assign({
          item_type: 'service',
          item_id: srv.id,
          item_name: srv.name,
          barber_id: apt.barber_id || getDefaultBarberId(),
          barberManualOverride: Boolean(apt.barber_id),
          booking: true,
          qty: 1
        }, posBookingLine(srv, apt)));
      }
      navigateTo('pos');
      showToast('info', 'Data booking ' + apt.queue_number + ' masuk ke keranjang Kasir (POS).' +
        (apt.dp_status === 'paid' ? ' DP ' + formatRupiah(apt.dp_amount) + ' otomatis dipotong dari tagihan.' : ''));
    }

    function changeAptStatus(aptId, status) {
      showLoading('Memperbarui status...');
      google.script.run
        .withSuccessHandler(function(r) {
          showToast('success', r.message || 'Status diperbarui.');
          refreshAllData(false);
        })
        .withFailureHandler(handleServerError)
        .updateAppointmentStatus(APP_STATE.authToken, aptId, status);
    }

    /* =========================================================================
       4. MODUL ANTREAN (WALK-IN & REAL-TIME QUEUE)
       ========================================================================= */
    function renderQueuePage() {
      var today = APP_STATE.data.serverDate;
      var queues = APP_STATE.data.appointments.filter(function(a) {
        return String(a.appointment_date) === today && ['waiting', 'in_progress', 'done', 'skipped'].indexOf(a.status) !== -1 && aptInBranch(a);
      });

      var cardsHtml = queues.map(function(q) {
        var badgeCls = q.status === 'in_progress' ? 'badge-blue' : (q.status === 'done' ? 'badge-green' : (q.status === 'skipped' ? 'badge-red' : 'badge-amber'));
        var statusLabel = q.status === 'in_progress' ? 'Sedang Dilayani' : (q.status === 'done' ? 'Selesai' : (q.status === 'skipped' ? 'Dilewati' : 'Menunggu'));

        return '<div class="card">' +
          '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;">' +
            '<span style="font-size:1.25rem;font-weight:800;color:var(--primary);">' + escapeHtml(q.queue_number) + '</span>' +
            '<span class="badge ' + badgeCls + '">' + statusLabel + '</span>' +
          '</div>' +
          '<div style="font-weight:700;font-size:1rem;">' + escapeHtml(getCustomerName(q.customer_id)) + '</div>' +
          '<div style="font-size:0.82rem;color:var(--text-muted);margin-top:4px;">Layanan: <strong>' + escapeHtml(getServiceName(q.service_id)) + '</strong></div>' +
          '<div style="font-size:0.82rem;color:var(--text-muted);">Barber: <strong>' + escapeHtml(getBarberName(q.barber_id)) + '</strong> • ' + escapeHtml(q.appointment_time) + '</div>' + aptBranchHtml(q) +
          '<div style="display:flex;flex-wrap:wrap;gap:6px;margin-top:12px;">' +
            (q.status === 'waiting' ? '<button type="button" class="btn btn-primary btn-sm" onclick="changeAptStatus(\'' + q.id + '\', \'in_progress\')">Mulai Layani</button>' : '') +
            (q.status === 'in_progress' ? '<button type="button" class="btn btn-primary btn-sm" onclick="checkoutFromBooking(\'' + q.id + '\')">Selesai & Bayar POS</button>' : '') +
            (q.status === 'waiting' ? '<button type="button" class="btn btn-secondary btn-sm" onclick="changeAptStatus(\'' + q.id + '\', \'skipped\')">Lewati</button>' : '') +
          '</div>' +
        '</div>';
      }).join('');

      var html =
        '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;">' +
          '<div>' +
            '<h3 style="font-size:1.05rem;font-weight:800;">Antrean Operasional Hari Ini (' + today + ')</h3>' +
            '<p style="font-size:0.8rem;color:var(--text-muted);">Pantau giliran kursi barber dan lanjutkan langsung ke Kasir POS</p>' +
          '</div>' +
          '<button type="button" class="btn btn-primary btn-sm" onclick="openQueueModal()"><i data-lucide="plus" style="width:15px;height:15px;"></i> Tambah Antrean Walk-in</button>' +
        '</div>' +
        '<div class="kpi-grid">' + (cardsHtml || '<div class="card" style="grid-column:1/-1;text-align:center;padding:28px;color:var(--text-muted);">Belum ada antrean berjalan hari ini.</div>') + '</div>';

      document.getElementById('mainContent').innerHTML = html;
    }

    function openQueueModal() {
      var custOpts = APP_STATE.data.customers.map(function(c) {
        return '<option value="' + c.id + '">' + escapeHtml(c.name) + ' (' + escapeHtml(c.phone) + ')</option>';
      }).join('');
      var brbOpts = APP_STATE.data.barbers.map(function(b) {
        return '<option value="' + b.id + '">' + escapeHtml(b.name) + '</option>';
      }).join('');
      var srvOpts = APP_STATE.data.services.filter(function(s) { return s.is_active; }).map(function(s) {
        return '<option value="' + s.id + '">' + escapeHtml(s.name) + ' (' + formatRupiah(s.price) + ')</option>';
      }).join('');

      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">Tambah Antrean Walk-in Baru</h3>' +
        '<form onsubmit="submitQueueForm(event)">' +
          '<div class="form-group"><label class="form-label">Pelanggan</label><select id="qCust" class="form-control" required>' + custOpts + '</select></div>' +
          '<div class="form-group"><label class="form-label">Barber</label><select id="qBrb" class="form-control" required>' + brbOpts + '</select></div>' +
          '<div class="form-group"><label class="form-label">Layanan</label><select id="qSrv" class="form-control" required>' + srvOpts + '</select></div>' +
          '<div class="form-group"><label class="form-label">Catatan (Opsional)</label><input type="text" id="qNotes" class="form-control" placeholder="Permintaan model potongan..."></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Masukkan Antrean</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function submitQueueForm(event) {
      event.preventDefault();
      var nowTime = new Date().toTimeString().slice(0, 5);
      var payload = {
        type: 'walk_in',
        customer_id: document.getElementById('qCust').value,
        barber_id: document.getElementById('qBrb').value,
        service_id: document.getElementById('qSrv').value,
        appointment_date: APP_STATE.data.serverDate,
        appointment_time: nowTime,
        status: 'waiting',
        notes: document.getElementById('qNotes').value
      };
      closeModal();
      showLoading('Menambahkan antrean...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveAppointment(APP_STATE.authToken, payload);
    }

    /* =========================================================================
       5. MODUL PELANGGAN & LOYALTY POINTS (CRM BARBERSHOP)
       ========================================================================= */
    function customerRowsHtml() {
      var q = APP_STATE.customerSearch.toLowerCase();
      var list = APP_STATE.data.customers.filter(function(c) {
        if (!q) return true;
        return String(c.name).toLowerCase().indexOf(q) !== -1 || String(c.phone).indexOf(q) !== -1;
      });

      var isOwnerOrManager = APP_STATE.currentUser && (APP_STATE.currentUser.role === 'owner' || APP_STATE.currentUser.role === 'manager');
      return list.map(function(c) {
        return '<tr>' +
          '<td><strong>' + escapeHtml(c.name) + '</strong></td>' +
          '<td><a href="https://wa.me/' + waPhone(c.phone) + '" target="_blank" style="color:var(--primary);font-weight:600;">' + escapeHtml(c.phone) + '</a></td>' +
          '<td>' + escapeHtml(getBarberName(c.favorite_barber_id)) + '</td>' +
          '<td style="max-width:260px;font-size:0.8rem;color:var(--text-muted);">' + escapeHtml(c.hair_notes || '-') + '</td>' +
          '<td><span class="badge badge-green">' + (c.total_visits || 0) + 'x</span></td>' +
          '<td><span class="badge badge-amber"><i data-lucide="star" style="width:12px;height:12px;"></i> ' + (c.loyalty_points || 0) + ' Pts</span></td>' +
          '<td>' +
            '<div style="display:flex;gap:6px;">' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="openMemberCard(\'' + c.id + '\')"><i data-lucide="id-card" style="width:13px;height:13px;"></i> Kartu</button>' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="openCustomerModal(\'' + c.id + '\')">Edit</button>' +
              (isOwnerOrManager ? '<button type="button" class="btn btn-danger btn-sm" onclick="confirmDeleteCustomer(\'' + c.id + '\')">Hapus</button>' : '') +
            '</div>' +
          '</td>' +
        '</tr>';
      }).join('') || '<tr><td colspan="7" style="text-align:center;padding:24px;color:var(--text-muted);">Data pelanggan tidak ditemukan.</td></tr>';
    }

    function renderCustomersPage() {
      var isOwnerOrManager = APP_STATE.currentUser && (APP_STATE.currentUser.role === 'owner' || APP_STATE.currentUser.role === 'manager');
      var settings = APP_STATE.data.settings || {};
      var ptsPerAmount = settings.loyalty_points_per_amount || 10000;
      var ptsEarned = settings.loyalty_points_earned || 10;

      var settingsBanner = isOwnerOrManager ?
        '<div style="background:var(--primary-soft);border:1px solid var(--primary-border);border-radius:var(--radius-sm);padding:12px;margin-bottom:16px;display:flex;flex-wrap:wrap;justify-content:space-between;align-items:center;gap:12px;">' +
          '<div>' +
            '<div style="font-weight:700;font-size:0.875rem;color:var(--primary);margin-bottom:2px;"><i data-lucide="award" style="width:16px;height:16px;vertical-align:text-bottom;"></i> Kebijakan Poin Loyalitas</div>' +
            '<div style="font-size:0.8rem;color:var(--text-muted);">Setiap kelipatan <strong>' + formatRupiah(ptsPerAmount) + '</strong> transaksi pembayaran, pelanggan otomatis mendapat <strong>' + ptsEarned + ' Poin</strong>.</div>' +
          '</div>' +
          (planAllows('loyalty') ? '<button type="button" class="btn btn-primary btn-sm" onclick="openLoyaltySettingsModal()">Atur Poin Loyalitas</button>' : '') +
        '</div>' : '';

      var dupCount = isOwnerOrManager ? customerDupGroups().length : 0;
      var dupBanner = dupCount ?
        '<div style="background:#FFF7E6;border:1px solid #F3D08A;border-radius:var(--radius-sm);padding:12px;margin-bottom:16px;display:flex;flex-wrap:wrap;justify-content:space-between;align-items:center;gap:12px;">' +
          '<div style="font-size:0.85rem;color:#7A4B00;"><strong>' + dupCount + ' nomor WhatsApp dipakai lebih dari satu pelanggan.</strong><br>Gabungkan agar poin dan riwayatnya menjadi satu.</div>' +
          '<button type="button" class="btn btn-primary btn-sm" onclick="openMergeCustomers()">Gabungkan Pelanggan</button>' +
        '</div>' : '';

      var html =
        settingsBanner + dupBanner +
        '<div class="card">' +
          '<div style="display:flex;flex-wrap:wrap;justify-content:space-between;align-items:center;gap:12px;margin-bottom:16px;">' +
            '<input type="text" class="form-control" style="max-width:300px;" placeholder="Cari nama atau nomor WA..." value="' + escapeHtml(APP_STATE.customerSearch) + '" oninput="setCustomerSearch(this.value)">' +
            '<button type="button" class="btn btn-primary btn-sm" onclick="openCustomerModal()"><i data-lucide="user-plus" style="width:15px;height:15px;"></i> Tambah Pelanggan</button>' +
          '</div>' +
          '<div class="table-responsive">' +
            '<table class="data-table">' +
              '<thead><tr><th>Nama</th><th>WhatsApp</th><th>Barber Favorit</th><th>Catatan Potongan</th><th>Kunjungan</th><th>Poin Loyalitas</th><th>Aksi</th></tr></thead>' +
              '<tbody id="custRows">' + customerRowsHtml() + '</tbody>' +
            '</table>' +
          '</div>' +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    /* =========================================================================
       KARTU MEMBER DIGITAL (gambar PNG ukuran kartu 85,6 x 54 mm, bisa diunduh, dibagikan, atau dicetak)
       Dibuat di perangkat dari data pelanggan; tidak memuat poin karena poin berubah setiap transaksi.
       ========================================================================= */
    function memberNo(c) { return 'M-' + String(c.id).replace(/[^A-Za-z0-9]/g, '').slice(-6).toUpperCase(); }
    function memberFitText(ctx, text, maxW, size, weight) {
      var s = size;
      do { ctx.font = weight + ' ' + s + 'px Poppins, Arial, sans-serif'; if (ctx.measureText(text).width <= maxW || s <= 24) break; s -= 2; } while (true);
      var t = String(text);
      while (ctx.measureText(t).width > maxW && t.length > 1) t = t.slice(0, -1);
      return t === String(text) ? t : t.replace(/\s+$/, '') + '…';
    }
    /* --- Desain kartu member per toko (settings.member_card); gambar latarnya diambil terpisah saat dibutuhkan --- */
    var CARD_COLORS = [['Biru', '#1D4FCB'], ['Hitam', '#1F2937'], ['Marun', '#8B1E2D'], ['Hijau', '#14653F'], ['Ungu', '#5B2A86'], ['Emas', '#A87408'], ['Krem', '#F0E2C8']];
    function memberCardConfig() {
      var j = {};
      try { j = JSON.parse((APP_STATE.data.settings || {}).member_card || '{}') || {}; } catch (e) {}
      return {
        color: /^#[0-9A-F]{6}$/i.test(j.color || '') ? j.color.toUpperCase() : '#1D4FCB', title: String(j.title || ''), note: String(j.note || ''),
        text: ['light', 'dark'].indexOf(j.text) >= 0 ? j.text : 'auto', shade: ['0', '60'].indexOf(String(j.shade)) >= 0 ? String(j.shade) : '35', bg_id: String(j.bg_id || '')
      };
    }
    function memberCardBg(bgId) {
      if (!bgId) return Promise.resolve('');
      var k = APP_STATE.cardBgCache;
      if (k && k.id === bgId) return Promise.resolve(k.src);
      return new Promise(function(resolve, reject) {
        google.script.run.withSuccessHandler(function(src) { APP_STATE.cardBgCache = { id: bgId, src: src || '' }; resolve(src || ''); })
          .withFailureHandler(reject).getMemberCardBg(APP_STATE.authToken);
      });
    }
    function cardLoadImage(src, cors) {
      return new Promise(function(resolve) {
        var im = new Image(); if (cors) im.crossOrigin = 'anonymous';
        var t = setTimeout(function() { resolve(null); }, 8000);
        im.onload = function() { clearTimeout(t); resolve(im.naturalWidth ? im : null); };
        im.onerror = function() { clearTimeout(t); resolve(null); };
        im.src = src;
      });
    }
    function hexRgb(h) { return [1, 3, 5].map(function(i) { return parseInt(h.substr(i, 2), 16); }); }
    function rgbLum(c) { var v = c.map(function(x) { x /= 255; return x <= 0.03928 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4); }); return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]; }
    function rgbDarken(c, k) { return 'rgb(' + c.map(function(x) { return Math.round(x * (1 - k)); }).join(',') + ')'; }
    /* draft (opsional) = {cfg, bg}: dipakai pratinjau di Pengaturan Toko sebelum disimpan */
    function drawMemberCard(c, canvas, draft) {
      var cfg = draft ? draft.cfg : memberCardConfig(), seq = canvas._seq = (canvas._seq || 0) + 1, bgFailed = false;
      var W = 1011, H = 638, shop = (APP_STATE.data.settings || {}).shop_name || 'BarberSync Pro';
      var ctx = canvas.getContext('2d');
      var rr = function(x, y, w, h, r) { ctx.beginPath(); ctx.moveTo(x + r, y); ctx.arcTo(x + w, y, x + w, y + h, r); ctx.arcTo(x + w, y + h, x, y + h, r); ctx.arcTo(x, y + h, x, y, r); ctx.arcTo(x, y, x + w, y, r); ctx.closePath(); };
      var fontsReady = (document.fonts && document.fonts.load) ? Promise.all([document.fonts.load('700 40px Poppins'), document.fonts.load('500 40px Poppins')]).catch(function() {}) : Promise.resolve();
      // logo toko = URL logo kustom di Pengaturan Toko (logo bawaan BarberSync tidak dipakai); gagal dimuat -> kartu tanpa logo
      var logoUrl = String((APP_STATE.data.settings || {}).logo_url || '').trim();
      var logoP = logoUrl ? cardLoadImage(logoUrl, true) : Promise.resolve(null);
      var bgP = (draft ? Promise.resolve(draft.bg) : memberCardBg(cfg.bg_id)).then(function(src) { return src ? cardLoadImage(src) : null; })
        .catch(function() { return null; }).then(function(im) { bgFailed = !im && !!(draft ? draft.bg : cfg.bg_id); return im; });
      return Promise.all([loadQrisLib('encode'), fontsReady, logoP, bgP]).then(function(rs) {
        if (canvas._seq !== seq) return {}; // sudah ada gambar yang lebih baru
        canvas.width = W; canvas.height = H;
        var logo = rs[2], bg = rs[3], rgb = hexRgb(cfg.color), lum = rgbLum(rgb);
        rr(0, 0, W, H, 44); ctx.save(); ctx.clip();
        if (bg) {
          var bk = Math.max(W / bg.naturalWidth, H / bg.naturalHeight), bw = bg.naturalWidth * bk, bh = bg.naturalHeight * bk;
          ctx.drawImage(bg, (W - bw) / 2, (H - bh) / 2, bw, bh);
          var px = ctx.getImageData(40, 40, 580, H - 80).data, sum = [0, 0, 0], cnt = 0; // rata-rata warna di belakang tulisan
          for (var q = 0; q < px.length; q += 4 * 97) { sum[0] += px[q]; sum[1] += px[q + 1]; sum[2] += px[q + 2]; cnt++; }
          rgb = sum.map(function(v) { return v / cnt; }); lum = rgbLum(rgb);
        }
        var light = cfg.text === 'light' || (cfg.text !== 'dark' && 1.05 / (lum + 0.05) >= 3);
        if (bg) {
          if (Number(cfg.shade)) { ctx.fillStyle = 'rgba(' + (light ? '0,0,0' : '255,255,255') + ',' + Number(cfg.shade) / 100 + ')'; ctx.fillRect(0, 0, W, H); }
        } else {
          var g = ctx.createLinearGradient(0, 0, W, H);
          g.addColorStop(0, cfg.color === '#1D4FCB' ? '#0F2A66' : light ? rgbDarken(rgb, 0.45) : cfg.color); g.addColorStop(1, light ? cfg.color : rgbDarken(rgb, 0.12));
          ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
          ctx.fillStyle = 'rgba(255,255,255,' + (light ? 0.07 : 0.25) + ')'; ctx.beginPath(); ctx.arc(W - 40, -20, 340, 0, Math.PI * 2); ctx.fill();
          ctx.fillStyle = 'rgba(255,255,255,' + (light ? 0.05 : 0.2) + ')'; ctx.beginPath(); ctx.arc(120, H + 80, 300, 0, Math.PI * 2); ctx.fill();
        }
        var ink = function(a) { return 'rgba(' + (light ? '255,255,255' : '17,24,39') + ',' + a + ')'; };
        ctx.restore();
        ctx.textBaseline = 'alphabetic'; ctx.textAlign = 'left';
        var left = 64, textW = 540, hx = left;
        if (logo) {
          // logo di kotak putih bersudut bulat, diskalakan utuh tanpa terpotong
          var ls = 112, lx = left, ly = 52;
          ctx.fillStyle = '#fff'; rr(lx, ly, ls, ls, 24); ctx.fill();
          var k = Math.min((ls - 20) / logo.naturalWidth, (ls - 20) / logo.naturalHeight);
          var lw = logo.naturalWidth * k, lh = logo.naturalHeight * k;
          ctx.drawImage(logo, lx + (ls - lw) / 2, ly + (ls - lh) / 2, lw, lh);
          hx = left + ls + 28; textW = 540 - (ls + 28);
        }
        ctx.fillStyle = ink(0.8);
        if ('letterSpacing' in ctx) ctx.letterSpacing = '6px';
        ctx.fillText(memberFitText(ctx, (cfg.title || 'KARTU MEMBER').toUpperCase(), textW, 26, '500'), hx, 92);
        if ('letterSpacing' in ctx) ctx.letterSpacing = '0px';
        ctx.fillStyle = ink(1);
        ctx.fillText(memberFitText(ctx, shop, textW, 46, '700'), hx, logo ? 146 : 160);
        ctx.fillStyle = light && cfg.color !== '#A87408' ? '#F6C453' : ink(0.9); ctx.fillRect(left, logo ? 190 : 190, 90, 6);
        ctx.fillStyle = ink(1);
        ctx.fillText(memberFitText(ctx, c.name, textW, 56, '700'), left, 440);
        ctx.fillStyle = ink(0.9);
        ctx.font = '500 32px Poppins, Arial, sans-serif';
        ctx.fillText(memberNo(c), left, 500);
        var since = c.created_at ? new Date(c.created_at) : null;
        if (since && !isNaN(since)) {
          ctx.font = '500 24px Poppins, Arial, sans-serif'; ctx.fillStyle = ink(0.75);
          ctx.fillText('Member sejak ' + ID_MONTHS_FULL[since.getMonth()] + ' ' + since.getFullYear(), left, 548);
        }
        // QR berisi nomor pelanggan (id), supaya mudah dicari/dipindai kasir
        var qr = qrcode(0, 'M'); qr.addData('BSM|' + c.id); qr.make();
        var n = qr.getModuleCount(), box = 300, mod = Math.floor(box / (n + 8)), qs = mod * n; // zona tenang 4 modul di tiap sisi
        var bx = W - 64 - box, by = 150;
        ctx.fillStyle = '#fff'; rr(bx, by, box, box, 28); ctx.fill();
        var ox = bx + Math.round((box - qs) / 2), oy = by + Math.round((box - qs) / 2);
        ctx.fillStyle = '#0B1B3F';
        for (var r = 0; r < n; r++) for (var k = 0; k < n; k++) if (qr.isDark(r, k)) ctx.fillRect(ox + k * mod, oy + r * mod, mod, mod);
        ctx.fillStyle = ink(0.85); ctx.textAlign = 'center'; ctx.font = '500 22px Poppins, Arial, sans-serif';
        ctx.fillText('Tunjukkan ke kasir', bx + box / 2, by + box + 44);
        if (cfg.note) { ctx.textAlign = 'left'; ctx.fillStyle = ink(0.9); ctx.fillText(memberFitText(ctx, cfg.note, W - 128, 24, '500'), left, 598); }
        return { bgFailed: bgFailed, hadLogoUrl: !!logoUrl, logo: !!logo };
      });
    }
    function openMemberCard(id) {
      var c = APP_STATE.data.customers.find(function(x) { return x.id === id; });
      if (!c) return;
      APP_STATE.memberCardId = id;
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:12px;">Kartu Member</h3>' +
        '<canvas id="memberCanvas" style="width:100%;height:auto;aspect-ratio:1011/638;border-radius:14px;box-shadow:0 6px 18px rgba(15,23,42,.18);display:block;"></canvas>' +
        '<div style="font-size:0.76rem;color:var(--text-muted);margin:10px 0 14px;">Gambar berukuran kartu (85,6 x 54 mm). <b>WhatsApp</b> membuka chat pelanggan langsung (gambar tersimpan di HP, lampirkan lewat ikon klip). <b>Bagikan</b> melampirkan gambar, lalu Anda memilih kontaknya sendiri.</div>' +
        '<div style="display:flex;gap:8px;flex-wrap:wrap;justify-content:flex-end;">' +
          '<button type="button" class="btn btn-secondary" onclick="closeModal()">Tutup</button>' +
          '<button type="button" class="btn btn-secondary" onclick="printMemberCard()"><i data-lucide="printer" style="width:15px;height:15px;"></i> Cetak</button>' +
          '<button type="button" class="btn btn-secondary" onclick="downloadMemberCard()"><i data-lucide="download" style="width:15px;height:15px;"></i> Unduh</button>' +
          '<button type="button" class="btn btn-secondary" onclick="shareMemberCard()"><i data-lucide="share-2" style="width:15px;height:15px;"></i> Bagikan</button>' +
          '<button type="button" class="btn btn-primary" onclick="whatsappMemberCard()"><i data-lucide="message-circle" style="width:15px;height:15px;"></i> WhatsApp</button>' +
        '</div>');
      drawMemberCard(c, document.getElementById('memberCanvas')).then(function(r) {
        if (r && r.bgFailed) showToast('warning', 'Gambar latar tidak bisa dimuat. Tutup lalu buka lagi kartunya.');
        else if (r && r.hadLogoUrl && !r.logo) showToast('warning', 'Logo toko tidak bisa dimuat, kartu dibuat tanpa logo.');
      }).catch(function(e) { showToast('error', (e && e.message) || 'Gagal membuat kartu.'); });
    }
    function memberCardBlob() {
      return new Promise(function(resolve, reject) {
        var cv = document.getElementById('memberCanvas');
        if (!cv) return reject(new Error('Kartu belum siap.'));
        cv.toBlob(function(b) { b ? resolve(b) : reject(new Error('Gagal membuat gambar.')); }, 'image/png');
      });
    }
    function memberCardFileName() {
      var c = APP_STATE.data.customers.find(function(x) { return x.id === APP_STATE.memberCardId; }) || {};
      return 'kartu-member-' + String(c.name || 'pelanggan').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') + '.png';
    }
    function downloadMemberCard() {
      memberCardBlob().then(function(b) {
        var a = document.createElement('a'); a.href = URL.createObjectURL(b); a.download = memberCardFileName();
        document.body.appendChild(a); a.click(); a.remove(); setTimeout(function() { URL.revokeObjectURL(a.href); }, 4000);
      }).catch(function(e) { showToast('error', e.message); });
    }
    function shareMemberCard() {
      var c = APP_STATE.data.customers.find(function(x) { return x.id === APP_STATE.memberCardId; });
      if (!c) return;
      var shop = (APP_STATE.data.settings || {}).shop_name || 'BarberSync Pro';
      var text = 'Kartu member ' + shop + ' untuk ' + c.name + ' (' + memberNo(c) + '). Simpan gambar ini dan tunjukkan saat berkunjung.';
      memberCardBlob().then(function(b) {
        var file = new File([b], memberCardFileName(), { type: 'image/png' });
        if (navigator.canShare && navigator.canShare({ files: [file] })) {
          return navigator.share({ files: [file], text: text }).catch(function(e) { if (e && e.name !== 'AbortError') throw e; });
        }
        // perangkat tanpa fitur bagikan gambar: unduh dulu, lalu buka WhatsApp untuk dilampirkan manual
        downloadMemberCard();
        showToast('info', 'Gambar diunduh. Lampirkan di WhatsApp.');
        window.open('https://wa.me/' + waPhone(c.phone) + '?text=' + encodeURIComponent(text), '_blank');
      }).catch(function(e) { showToast('error', (e && e.message) || 'Gagal membagikan kartu.'); });
    }
    function whatsappMemberCard() {
      var c = APP_STATE.data.customers.find(function(x) { return x.id === APP_STATE.memberCardId; });
      if (!c) return;
      var shop = (APP_STATE.data.settings || {}).shop_name || 'BarberSync Pro';
      var text = 'Halo ' + c.name + ', ini kartu member ' + shop + ' Anda (' + memberNo(c) + '). Simpan gambar kartu ini dan tunjukkan ke kasir saat berkunjung.';
      var url = 'https://wa.me/' + waPhone(c.phone) + '?text=' + encodeURIComponent(text);
      if (!waPhone(c.phone)) showToast('warning', 'Nomor WhatsApp pelanggan belum diisi; pilih kontak sendiri.');
      // gambar diunduh dulu agar bisa dilampirkan di chat, lalu chat pelanggan dibuka
      memberCardBlob().then(function(b) {
        var a = document.createElement('a'); a.href = URL.createObjectURL(b); a.download = memberCardFileName();
        document.body.appendChild(a); a.click(); a.remove(); setTimeout(function() { URL.revokeObjectURL(a.href); }, 4000);
        showToast('success', 'Gambar tersimpan. Di WhatsApp, ketuk ikon klip lalu pilih gambar kartu.');
        setTimeout(function() { if (!window.open(url, '_blank')) window.location.href = url; }, 700);
      }).catch(function(e) { showToast('error', (e && e.message) || 'Gagal menyiapkan kartu.'); });
    }
    function printMemberCard() {
      var cv = document.getElementById('memberCanvas');
      if (!cv) return;
      var w = window.open('', '_blank');
      if (!w) { showToast('warning', 'Pop-up diblokir. Gunakan tombol Unduh lalu cetak gambarnya.'); return; }
      w.document.write('<!DOCTYPE html><html><head><title>Kartu Member</title><style>@page{size:A4;margin:12mm}body{margin:0}img{width:85.6mm;height:54mm;display:block}</style></head><body><img src="' + cv.toDataURL('image/png') + '"></body></html>');
      w.document.close();
      w.onload = function() { w.focus(); w.print(); };
    }

    function setCustomerSearch(v) {
      APP_STATE.customerSearch = v;
      // hanya daftar yang digambar ulang; kolom ketik tidak disentuh agar keyboard HP tetap terbuka
      var body = document.getElementById('custRows');
      if (!body) { renderCustomersPage(); return; }
      body.innerHTML = customerRowsHtml();
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    function openCustomerModal(custId, prefill) {
      var c = custId ? APP_STATE.data.customers.find(function(x) { return x.id === custId; }) : null;
      prefill = prefill || {};
      var isOwnerOrManager = APP_STATE.currentUser && (APP_STATE.currentUser.role === 'owner' || APP_STATE.currentUser.role === 'manager');
      var brbOpts = '<option value="">-- Tidak Ada --</option>' +
        APP_STATE.data.barbers.map(function(b) {
          var sel = c && c.favorite_barber_id === b.id ? 'selected' : '';
          return '<option value="' + b.id + '" ' + sel + '>' + escapeHtml(b.name) + '</option>';
        }).join('');

      var pointsInputHtml = isOwnerOrManager ?
        '<div class="form-group"><label class="form-label">Poin Loyalitas</label><input type="number" min="0" id="cstPoints" class="form-control" value="' + (c ? Number(c.loyalty_points || 0) : 0) + '"></div>' : '';

      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">' + (c ? 'Edit Data Pelanggan' : 'Tambah Pelanggan Baru') + '</h3>' +
        '<form onsubmit="submitCustomerForm(event, \'' + (c ? c.id : '') + '\')">' +
          '<div class="form-group"><label class="form-label">Nama Lengkap</label><input type="text" id="cstName" class="form-control" value="' + escapeHtml(c ? c.name : (prefill.name || '')) + '" required></div>' +
          '<div class="form-group"><label class="form-label">Nomor WhatsApp</label><input type="text" id="cstPhone" class="form-control" placeholder="0812..." value="' + escapeHtml(c ? c.phone : (prefill.phone || '')) + '" required></div>' +
          '<div class="form-group"><label class="form-label">Barber Favorit</label><select id="cstFavBarber" class="form-control">' + brbOpts + '</select></div>' +
          pointsInputHtml +
          '<div class="form-group"><label class="form-label">Catatan Potongan Rambut (Hair Notes)</label><textarea id="cstNotes" class="form-control" rows="3" placeholder="Contoh: Mid fade guard 1.5, bagian atas gunting tipis...">' + escapeHtml(c ? c.hair_notes : '') + '</textarea></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Pelanggan</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function openLoyaltySettingsModal() {
      var settings = APP_STATE.data.settings || {};
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">Pengaturan Poin Loyalitas Pelanggan</h3>' +
        '<form onsubmit="submitLoyaltySettings(event)">' +
          '<div class="form-group"><label class="form-label">Kelipatan Nominal Transaksi (Rp)</label><input type="number" min="1000" id="loyaltyAmount" class="form-control" value="' + (settings.loyalty_points_per_amount || 10000) + '" required></div>' +
          '<div class="form-group"><label class="form-label">Jumlah Poin Didapat per Kelipatan</label><input type="number" min="1" id="loyaltyPoints" class="form-control" value="' + (settings.loyalty_points_earned || 10) + '" required></div>' +
          '<div class="form-group"><label class="form-label">Nilai Tukar 1 Poin ke Rupiah (Rp)</label><input type="number" min="1" id="loyaltyRedemptionRate" class="form-control" value="' + (settings.loyalty_redemption_rate || 1000) + '" required></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;margin-top:16px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Pengaturan</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function submitLoyaltySettings(event) {
      event.preventDefault();
      var payload = {
        loyalty_points_per_amount: document.getElementById('loyaltyAmount').value,
        loyalty_points_earned: document.getElementById('loyaltyPoints').value,
        loyalty_redemption_rate: document.getElementById('loyaltyRedemptionRate').value
      };
      closeModal();
      showLoading('Menyimpan pengaturan poin...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveShopSettings(APP_STATE.authToken, payload);
    }

    // Kunci pembanding nomor: 0812, 62812, +62 812, dan 812 dianggap sama (aturan yang sama ada di save_customer)
    function phoneKey(p) { return String(p || '').replace(/[^0-9]/g, '').replace(/^(62)?0*/, ''); }
    /* Cegah pelanggan ganda sebelum menyimpan. Formulir tetap terbuka agar ketikan tidak hilang.
       Nomor sama: ditolak (bisa langsung memakai pelanggan yang ada bila onUse diberikan).
       Nama sama: hanya diperingatkan, karena dua orang bisa bernama sama. */
    function checkCustomerDuplicate(name, phone, selfId, onUse, proceed) {
      var list = (APP_STATE.data.customers || []).filter(function(x) { return x.id !== selfId; });
      var self = selfId ? (APP_STATE.data.customers || []).find(function(x) { return x.id === selfId; }) : null;
      var nameKey = function(v) { return String(v || '').trim().toLowerCase().replace(/\s+/g, ' '); };
      var key = phoneKey(phone), nk = nameKey(name);
      var same = key.length >= 8 && !(self && phoneKey(self.phone) === key) ? list.find(function(x) { return phoneKey(x.phone) === key; }) : null;
      if (same) {
        Swal.fire({
          icon: 'warning',
          title: 'Nomor sudah terdaftar',
          html: 'Nomor <b>' + escapeHtml(phone) + '</b> sudah dipakai pelanggan <b>' + escapeHtml(same.name) + '</b>.',
          showCancelButton: !!onUse,
          confirmButtonText: onUse ? 'Pakai pelanggan ini' : 'Periksa lagi',
          cancelButtonText: 'Periksa lagi',
          reverseButtons: true
        }).then(function(res) { if (onUse && res.isConfirmed) onUse(same); });
        return;
      }
      var twins = self && nameKey(self.name) === nk ? [] : list.filter(function(x) { return nameKey(x.name) === nk; });
      if (!twins.length) { proceed(); return; }
      Swal.fire({
        icon: 'question',
        title: 'Nama sudah ada',
        html: 'Sudah ada pelanggan bernama <b>' + escapeHtml(twins[0].name) + '</b> dengan nomor ' +
          twins.slice(0, 3).map(function(x) { return '<b>' + escapeHtml(x.phone || '-') + '</b>'; }).join(', ') + (twins.length > 3 ? ', dan lainnya' : '') +
          '. Simpan hanya bila ini orang yang berbeda.',
        showCancelButton: true,
        confirmButtonText: 'Orang berbeda, simpan',
        cancelButtonText: 'Periksa lagi',
        reverseButtons: true
      }).then(function(res) { if (res.isConfirmed) proceed(); });
    }

    function submitCustomerForm(event, custId) {
      event.preventDefault();
      var pointsEl = document.getElementById('cstPoints');
      var payload = {
        id: custId || '',
        name: document.getElementById('cstName').value,
        phone: document.getElementById('cstPhone').value,
        favorite_barber_id: document.getElementById('cstFavBarber').value,
        hair_notes: document.getElementById('cstNotes').value,
        loyalty_points: pointsEl ? Number(pointsEl.value || 0) : undefined
      };
      var onUse = !custId && APP_STATE.activePage === 'pos' ? function(c) { closeModal(); pickPosCustomer(c.id); } : null;
      checkCustomerDuplicate(payload.name, payload.phone, custId || '', onUse, function() { sendCustomerForm(payload); });
    }
    function sendCustomerForm(payload) {
      closeModal();
      showLoading('Menyimpan pelanggan...');
      google.script.run
        .withSuccessHandler(function(r) {
          if (r.id && APP_STATE.activePage === 'pos') {
            APP_STATE.pos.selectedCustomerId = r.id;
            APP_STATE.pos.custQuery = '';
            APP_STATE.pos.custPhone = '';
          }
          showToast('success', r.message);
          refreshAllData(false);
        })
        .withFailureHandler(handleServerError)
        .saveCustomer(APP_STATE.authToken, payload);
    }

    // Hasil hapus staf/pelanggan: bila diarsipkan, tampilkan penjelasannya sampai ditutup
    // (toast biasa langsung tertimpa toast "Data berhasil disinkronkan").
    function showDeleteResult(r) {
      if (r && r.archived) {
        hideLoading();
        Swal.fire({ icon: 'info', title: 'Diarsipkan', text: r.message, confirmButtonText: 'Mengerti' })
          .then(function() { refreshAllData(false); });
        return;
      }
      showToast('success', r.message);
      refreshAllData(false);
    }

    /* Gabungkan pelanggan ganda (nomor sama). Yang dipertahankan: poin terbanyak, lalu kunjungan terbanyak,
       lalu yang paling lama terdaftar. Urutan ini sama dengan merge_customers di database. */
    function customerDupGroups() {
      var map = {};
      (APP_STATE.data.customers || []).forEach(function(c) {
        var k = phoneKey(c.phone);
        if (k.length >= 8) (map[k] = map[k] || []).push(c);
      });
      return Object.keys(map).filter(function(k) { return map[k].length > 1; }).map(function(k) {
        return map[k].sort(function(a, b) {
          return Number(b.loyalty_points || 0) - Number(a.loyalty_points || 0) || Number(b.total_visits || 0) - Number(a.total_visits || 0) ||
            (String(a.created_at) < String(b.created_at) ? -1 : String(a.created_at) > String(b.created_at) ? 1 : (a.id < b.id ? -1 : 1));
        });
      });
    }
    function openMergeCustomers() {
      var groups = customerDupGroups();
      if (!groups.length) { closeModal(); showToast('success', 'Tidak ada nomor pelanggan yang ganda.'); return; }
      var info = function(c) { return Number(c.loyalty_points || 0).toLocaleString('id-ID') + ' poin, ' + Number(c.total_visits || 0) + 'x kunjungan'; };
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:6px;">Gabungkan Pelanggan</h3>' +
        '<p style="font-size:0.8rem;color:var(--text-muted);margin:0 0 14px;">Data dengan poin terbanyak dipertahankan. Poin dan kunjungan dijumlahkan, riwayat transaksi dan booking ikut dipindahkan.</p>' +
        groups.map(function(g) {
          return '<div style="border:1px solid var(--border);border-radius:var(--radius-sm);padding:12px;margin-bottom:12px;">' +
            '<div style="font-weight:700;margin-bottom:8px;">' + escapeHtml(g[0].phone) + '</div>' +
            g.map(function(c, i) {
              return '<div style="display:flex;justify-content:space-between;align-items:center;gap:8px;padding:6px 0;font-size:0.85rem;">' +
                '<div><strong>' + escapeHtml(c.name) + '</strong><br><span style="color:var(--text-muted);">' + info(c) + '</span></div>' +
                (i === 0 ? '<span class="badge badge-green">Dipertahankan</span>' : '<span class="badge badge-amber">Digabungkan</span>') + '</div>';
            }).join('') +
            '<div style="text-align:right;margin-top:8px;"><button type="button" class="btn btn-primary btn-sm" onclick="confirmMergeCustomers(\'' + phoneKey(g[0].phone) + '\')">Gabungkan</button></div>' +
          '</div>';
        }).join('') +
        '<div style="text-align:right;"><button type="button" class="btn btn-secondary" onclick="closeModal()">Tutup</button></div>');
    }
    function confirmMergeCustomers(key) {
      var g = customerDupGroups().find(function(x) { return phoneKey(x[0].phone) === key; });
      if (!g) { openMergeCustomers(); return; }
      var sum = function(f) { return g.reduce(function(t, c) { return t + Number(c[f] || 0); }, 0); };
      Swal.fire({
        title: 'Gabungkan ' + g.length + ' data?', icon: 'warning', showCancelButton: true, reverseButtons: true,
        confirmButtonText: 'Ya, gabungkan', cancelButtonText: 'Batal',
        html: 'Semua menjadi <b>' + escapeHtml(g[0].name) + '</b> dengan <b>' + sum('loyalty_points').toLocaleString('id-ID') + ' poin</b> dan <b>' + sum('total_visits') + 'x</b> kunjungan.' +
          '<br><br>Penggabungan <b>tidak bisa dibatalkan</b>. Pastikan ini orang yang sama, bukan keluarga yang memakai satu nomor.'
      }).then(function(res) {
        if (!res.isConfirmed) return;
        closeModal();
        showLoading('Menggabungkan pelanggan...');
        google.script.run
          .withSuccessHandler(function(r) {
            if (g.some(function(c) { return c.id === APP_STATE.pos.selectedCustomerId; })) APP_STATE.pos.selectedCustomerId = r.id;
            showToast('success', r.message);
            refreshAllData(false);
          })
          .withFailureHandler(handleServerError)
          .mergeCustomers(APP_STATE.authToken, g.map(function(c) { return c.id; }));
      });
    }

    function confirmDeleteCustomer(id) {
      Swal.fire({
        title: 'Hapus Pelanggan?', icon: 'warning', showCancelButton: true, confirmButtonColor: '#C2412F',
        confirmButtonText: 'Ya, hapus', cancelButtonText: 'Batal',
        text: 'Jika pelanggan ini sudah punya riwayat transaksi atau booking, datanya diarsipkan: tidak muncul lagi di daftar, tetapi riwayatnya tetap utuh.'
      }).then(function(res) {
        if (res.isConfirmed) {
          showLoading('Menghapus...');
          google.script.run
            .withSuccessHandler(showDeleteResult)
            .withFailureHandler(handleServerError)
            .deleteCustomer(APP_STATE.authToken, id);
        }
      });
    }

    /* =========================================================================
       6. MODUL DATA BARBER & STAFF (GAJI POKOK, PROTEKSI GAJI & AKUN LOGIN)
       ========================================================================= */
    function renderBarbersPage() {
      var meUser = APP_STATE.currentUser || {};
      var ownerHasRow = APP_STATE.data.barbers.some(function(b) { return b.user_id === meUser.id; });
      var ownerInvite = (meUser.role === 'owner' && !ownerHasRow)
        ? '<div class="reward-strip" style="margin-bottom:16px;"><div class="ic"><i data-lucide="scissors"></i></div>' +
            '<div class="tx"><b>Owner juga melayani pelanggan?</b><span>Daftarkan diri Anda sebagai barber agar bisa dipilih di Kasir, menerima booking, dan tercatat komisinya. Akun Owner tetap sama.</span></div>' +
            '<button type="button" class="btn btn-primary btn-sm" onclick="openBarberModal(\'\', true)">Daftarkan Saya</button></div>'
        : '';
      // Manajer lewat peran per cabang hanya mengelola staf cabang tugasnya (dibatasi juga di database)
      var staff = APP_STATE.data.barbers.filter(function(b) {
        return !APP_STATE.data.branchRoleScoped || b.user_id === meUser.id || b.branch_id === getMyBranchId();
      });
      var cards = staff.map(function(b) {
        var linkedUser = APP_STATE.data.users.find(function(u) { return u.id === b.user_id; });
        var staffEmail = linkedUser ? linkedUser.email : 'Belum terhubung';
        var commLabel = b.commission_type === 'percent' ? (b.commission_value + '% / layanan') : (formatRupiah(b.commission_value) + ' / layanan');
        var bonusLabel = b.bonus_type === 'percent'
          ? (b.bonus_amount + '% dari omzet (Target: ' + formatRupiah(b.bonus_target) + ')')
          : (formatRupiah(b.bonus_amount) + ' (Target: ' + formatRupiah(b.bonus_target) + ')');
        var statusBadge = b.status === 'available' ? 'badge-green' : (b.status === 'busy' ? 'badge-amber' : 'badge-gray');

        return '<div class="card">' +
          '<div style="display:flex;justify-content:space-between;align-items:flex-start;gap:8px;margin-bottom:10px;">' +
            '<div>' +
              '<h4 style="font-size:1.05rem;font-weight:800;">' + escapeHtml(b.name) + (linkedUser && linkedUser.role === 'owner' ? ' <span class="badge badge-blue" style="vertical-align:middle;">Owner</span>' : '') + '</h4>' +
              '<div style="font-size:0.78rem;color:var(--text-muted);">Login: ' + escapeHtml(staffEmail) + '</div>' +
              '<div style="font-size:0.78rem;color:var(--text-muted);">Cabang: ' + escapeHtml(b.branch_id ? getBranchName(b.branch_id) : 'Semua cabang') + '</div>' +
              branchRolesChipsHtml(b.id) +
            '</div>' +
            '<span class="badge ' + statusBadge + '">' + escapeHtml(statusLabel(b.status)) + '</span>' +
          '</div>' +
          '<div style="background:#F5F7FB;border:1px solid var(--border);border-radius:var(--radius-sm);padding:10px;font-size:0.82rem;margin-bottom:12px;">' +
            '<div style="display:flex;justify-content:space-between;margin-bottom:4px;"><span>Gaji Pokok / bln:</span><strong>' + formatRupiah(b.base_salary || 0) + '</strong></div>' +
            '<div style="display:flex;justify-content:space-between;margin-bottom:4px;"><span>Proteksi Gaji Min.:</span><strong style="color:var(--primary);">' + formatRupiah(b.salary_protection || 0) + '</strong></div>' +
            '<div style="display:flex;justify-content:space-between;margin-bottom:4px;"><span>Gaji Harian:</span><strong>' + (b.daily_allowance == null ? 'Ikut toko (' + formatRupiah(shopDailyAllowance()) + ')' : formatRupiah(b.daily_allowance)) + '</strong></div>' +
            '<div style="display:flex;justify-content:space-between;margin-bottom:4px;"><span>Komisi Jasa:</span><strong>' + escapeHtml(commLabel) + '</strong></div>' +
            '<div style="display:flex;justify-content:space-between;"><span>Bonus Target:</span><strong>' + escapeHtml(bonusLabel) + '</strong></div>' +
          '</div>' +
          '<div style="display:flex;flex-wrap:wrap;gap:6px;">' +
            '<button type="button" class="btn btn-secondary btn-sm" onclick="openBarberModal(\'' + b.id + '\')">Edit Staff</button>' +
            '<select class="form-control" style="width:auto;min-height:36px;padding:4px 8px;font-size:0.8rem;" onchange="changeBarberStatus(\'' + b.id + '\', this.value)">' +
              '<option value="available" ' + (b.status === 'available' ? 'selected' : '') + '>Available</option>' +
              '<option value="busy" ' + (b.status === 'busy' ? 'selected' : '') + '>Busy</option>' +
              '<option value="off" ' + (b.status === 'off' ? 'selected' : '') + '>Off</option>' +
            '</select>' +
            '<button type="button" class="btn btn-danger btn-sm" onclick="confirmDeleteBarber(\'' + b.id + '\')">Hapus</button>' +
          '</div>' +
        '</div>';
      }).join('');

      var html =
        '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;">' +
          '<div>' +
            '<h3 style="font-size:1.05rem;font-weight:800;">Manajemen Staff & Kapster</h3>' +
            '<p style="font-size:0.8rem;color:var(--text-muted);">Kelola akun login staff, gaji pokok bulanan, proteksi gaji minimum komisi, serta target bonus</p>' +
          '</div>' +
          '<button type="button" class="btn btn-primary btn-sm" onclick="openBarberModal()"><i data-lucide="user-plus" style="width:15px;height:15px;"></i> Tambah Staff</button>' +
        '</div>' +
        ownerInvite +
        '<div class="grid-2">' + (cards || '<div class="card">Belum ada data staff.</div>') + '</div>';

      document.getElementById('mainContent').innerHTML = html;
    }

    function openBarberModal(barberId, ownerSelf) {
      var b = barberId ? APP_STATE.data.barbers.find(function(x) { return x.id === barberId; }) : null;
      var linkedUser = (b && b.user_id) ? APP_STATE.data.users.find(function(u) { return u.id === b.user_id; }) : null;
      var me = APP_STATE.currentUser || {};
      var isOwnerRow = !!ownerSelf || !!(linkedUser && linkedUser.role === 'owner');
      if (isOwnerRow && me.role !== 'owner') { showToast('warning', 'Data barber milik Owner hanya dapat diubah oleh Owner.'); return; }
      var formUserId = b ? (b.user_id || '') : (ownerSelf ? me.id : '');
      var curMonth = (APP_STATE.data.serverDate || new Date().toISOString()).slice(0, 7);
      var bonusType = (b && b.bonus_type) ? b.bonus_type : 'fixed';
      var currentStaffRole = (b && b.staff_role) ? b.staff_role : (linkedUser ? ((linkedUser.role === 'owner' || linkedUser.role === 'manager') ? 'manager' : (linkedUser.role === 'admin' ? 'cashier' : 'barber')) : 'barber');

      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">' + (isOwnerRow ? (b ? 'Edit Data Barber (Owner)' : 'Daftarkan Owner sebagai Barber') : (b ? 'Edit Data Staff' : 'Tambah Staff Baru')) + '</h3>' +
        '<form onsubmit="submitBarberForm(event, \'' + (b ? b.id : '') + '\', \'' + formUserId + '\')">' +
          '<div class="form-group"><label class="form-label">' + (isOwnerRow ? 'Nama Tampil sebagai Barber' : 'Nama Lengkap Staff') + '</label><input type="text" id="brbName" class="form-control" value="' + escapeHtml(b ? b.name : (isOwnerRow ? (me.name || '') : '')) + '" required></div>' +
          (isOwnerRow
            ? '<div class="reward-strip" style="margin-bottom:12px;padding:10px 12px;"><div class="ic" style="width:36px;height:36px;"><i data-lucide="shield-check"></i></div><div class="tx"><b>Akun login: Owner</b><span>Owner tetap memegang akses penuh. Data ini hanya agar Owner bisa dipilih sebagai barber, menerima booking, dan tercatat komisinya.</span></div></div>' +
              '<input type="hidden" id="brbStaffRole" value="barber"><input type="hidden" id="brbEmail" value=""><input type="hidden" id="brbPass" value="">'
            : '') +
          (isOwnerRow ? '' : 
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Jabatan / Role Staff</label>' +
              '<select id="brbStaffRole" class="form-control">' +
                '<option value="barber" ' + (currentStaffRole === 'barber' ? 'selected' : '') + '>Barber (Kapster)</option>' +
                '<option value="cashier" ' + (currentStaffRole === 'cashier' ? 'selected' : '') + '>Kasir</option>' +
                '<option value="manager" ' + (currentStaffRole === 'manager' ? 'selected' : '') + '>Manager</option>' +
              '</select>' +
            '</div>' +
            '<div class="form-group"><label class="form-label">Email Staff (Login Aplikasi)</label><input type="email" id="brbEmail" class="form-control" value="' + escapeHtml(linkedUser ? linkedUser.email : '') + '" placeholder="staff@barbersync.id" ' + (!b ? 'required' : '') + '></div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">' + (b ? 'Password Baru (Opsional)' : 'Password Login') + '</label><input type="password" id="brbPass" class="form-control" placeholder="' + (b ? 'Kosongkan jika tetap' : PASS_RULE_TEXT) + '" ' + (!b ? 'required' : '') + '></div>') +
          (APP_STATE.currentUser.role === 'owner'
            ? '<div class="form-group"><label class="form-label">Cabang Utama</label><select id="brbBranch" class="form-control">' + branchOptionsHtml(b ? (b.branch_id || '') : '', true, 'Semua cabang (tidak dibatasi)') + '</select>' +
              '<div style="font-size:0.74rem;color:var(--text-muted);margin-top:4px;">' + (isOwnerRow ? 'Cabang tempat Owner biasa melayani pelanggan. Akses Owner tetap mencakup semua cabang.' : 'Dipakai untuk gaji & bon, dan sebagai cabang awal di Jadwal Kerja. Cabang tugas tiap hari (shift, Kasir, booking) mengikuti Jadwal Kerja. Hanya Owner yang dapat mengubahnya.') + '</div></div>'
            : '<div class="form-group"><label class="form-label">Cabang Utama</label><div class="form-control" style="background:#F5F7FB;">' + escapeHtml(b && b.branch_id ? getBranchName(b.branch_id) : 'Semua cabang') + '</div><div style="font-size:0.74rem;color:var(--text-muted);margin-top:4px;">Untuk gaji & bon. Cabang tugas harian mengikuti Jadwal Kerja. Hanya dapat diubah oleh Owner.</div></div>') +
          (me.role === 'owner' && !isOwnerRow ? branchRolesFieldHtml(b, linkedUser) : '') +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label" for="brbBaseSalary">Gaji Pokok per Bulan (Rp)</label><input type="text" inputmode="numeric" autocomplete="off" id="brbBaseSalary" class="form-control" oninput="moneyInput(this)" value="' + moneyText((b ? Number(b.base_salary || 0) : (isOwnerRow ? 0 : 2000000))) + '" required></div>' +
            '<div class="form-group"><label class="form-label" for="brbSalaryProtection">Proteksi Gaji Bulanan (Rp)</label><input type="text" inputmode="numeric" autocomplete="off" id="brbSalaryProtection" class="form-control" oninput="moneyInput(this)" value="' + moneyText((b ? Number(b.salary_protection || 0) : (isOwnerRow ? 0 : 1500000))) + '" title="Jaminan komisi minimum apabila total komisi di bawah nominal ini"></div>' +
          '</div>' +
          '<p style="font-size:0.75rem;color:var(--text-muted);margin:-8px 0 12px;">*Proteksi Gaji Bulanan: jika total komisi sebulan di bawah nominal ini, barber menerima tambahan sampai nominal proteksi. Proteksi hanya berlaku di bulan yang dicentang Owner sebagai masuk kerja penuh (min. 8 jam/hari sesuai jadwal, libur maks. 4x sebulan) di menu Gaji & Komisi. Komisi layanan ikut terpotong diskon & tukar poin, minimal Rp10.000 per layanan.</p>' +
          barberDailyFieldHtml(b) +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Tipe Komisi Jasa</label>' +
              '<select id="brbCommType" class="form-control">' +
                '<option value="percent" ' + (!b || b.commission_type === 'percent' ? 'selected' : '') + '>Persentase (%)</option>' +
                '<option value="fixed" ' + (b && b.commission_type === 'fixed' ? 'selected' : '') + '>Nominal Tetap (Rp)</option>' +
              '</select>' +
            '</div>' +
            '<div class="form-group"><label class="form-label">Nilai Komisi</label><input type="number" min="0" id="brbCommVal" class="form-control" value="' + (b ? Number(b.commission_value || 0) : 40) + '" required></div>' +
          '</div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label" for="brbBonusTarget">Target Omzet Bonus (Rp)</label><input type="text" inputmode="numeric" autocomplete="off" id="brbBonusTarget" class="form-control" oninput="moneyInput(this)" value="' + moneyText((b ? Number(b.bonus_target || 0) : (isOwnerRow ? 0 : 3000000))) + '"></div>' +
            '<div class="form-group"><label class="form-label">Tipe Bonus Target</label>' +
              '<select id="brbBonusType" class="form-control">' +
                '<option value="fixed" ' + (bonusType === 'fixed' ? 'selected' : '') + '>Nominal Tetap (Rp)</option>' +
                '<option value="percent" ' + (bonusType === 'percent' ? 'selected' : '') + '>Persentase dari Total Omzet (%)</option>' +
              '</select>' +
            '</div>' +
          '</div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Nilai Bonus Target</label><input type="number" min="0" id="brbBonusAmt" class="form-control" value="' + (b ? Number(b.bonus_amount || 0) : (isOwnerRow ? 0 : 250000)) + '"></div>' +
            '<div class="form-group"><label class="form-label">Status</label>' +
              '<select id="brbStatus" class="form-control">' +
                '<option value="available" ' + (!b || b.status === 'available' ? 'selected' : '') + '>Available</option>' +
                '<option value="busy" ' + (b && b.status === 'busy' ? 'selected' : '') + '>Busy</option>' +
                '<option value="off" ' + (b && b.status === 'off' ? 'selected' : '') + '>Off</option>' +
              '</select>' +
            '</div>' +
          '</div>' +
          (me.role === 'owner' ? '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label" for="brbStart">Mulai bekerja (bulan)</label><input type="month" id="brbStart" class="form-control" max="' + curMonth + '" value="' + escapeHtml(b ? (b.start_month || '') : curMonth) + '">' +
              '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:4px;">Sebelum bulan ini gaji pokok tidak dihitung.' + (b && !b.start_month ? ' Kosong = mengikuti aktivitas pertamanya.' : '') + '</div></div>' +
            (b ? '<div class="form-group"><label class="form-label" for="brbPayMonth">Perubahan gaji berlaku mulai</label><input type="month" id="brbPayMonth" class="form-control" max="' + curMonth + '" value="' + curMonth + '" required>' +
              '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:4px;">Untuk gaji pokok, gaji harian, proteksi, dan bonus. Bulan sebelumnya tetap memakai angka lama.</div></div>' : '') +
          '</div>' : '') +
          '<div style="display:flex;gap:8px;justify-content:flex-end;margin-top:14px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Staff</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    /* Gaji harian per staf (uang harian Absensi). Kosong = ikut nominal toko, 0 = tidak dapat. */
    function shopDailyAllowance() {
      var v = ((APP_STATE.data || {}).settings || {}).att_daily_allowance;
      return v == null || v === '' ? 10000 : Number(v); // 10000 = bawaan attendance_settings()
    }
    function barberDailyFieldHtml(b) {
      var v = b ? b.daily_allowance : null;
      var on = ((APP_STATE.data || {}).settings || {}).att_enabled === 'true';
      return '<div class="form-group"><label class="form-label" for="brbDaily">Gaji Harian per Hari Masuk (Rp)</label>' +
        '<input type="text" inputmode="numeric" autocomplete="off" id="brbDaily" class="form-control" oninput="moneyInput(this)" value="' + (v == null ? '' : moneyText(v)) + '" placeholder="Ikut nominal toko: ' + moneyText(shopDailyAllowance()) + '">' +
        '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:4px;">Uang harian untuk setiap hari masuk tepat waktu sesuai jadwal bulanan di menu Absensi. Kosongkan untuk ikut nominal toko, isi 0 jika staf ini tidak mendapat.' +
        (on ? '' : ' <b>Belum masuk gaji karena Absensi belum dinyalakan' + (((APP_STATE.currentUser || {}).role === 'owner') ? ' (menu Absensi, tab Aturan)' : '') + '.</b>') + '</div></div>';
    }

    /* Peran per cabang: diatur Owner untuk staf yang sudah punya akun login */
    function branchRolesFieldHtml(b, linkedUser) {
      var cur = b ? staffBranchRolesOf(b.id) : {};
      // cabang nonaktif yang masih punya peran tetap ditampilkan, supaya tidak terhapus diam-diam
      var list = (APP_STATE.data.branches || []).filter(function(br) { return br.is_active || cur[br.id]; });
      if (!APP_STATE.data.staffBranchRoles || (list.length < 2 && !Object.keys(cur).length)) return '';
      var note = function(t) { return '<div style="font-size:0.78rem;color:var(--text-muted);margin-top:4px;">' + t + '</div>'; };
      if (!linkedUser) {
        return '<div class="form-group"><div class="form-label">Peran per Cabang</div>' + note('Simpan staf ini dulu, lalu buka Edit Staff untuk memberi peran berbeda di tiap cabang.') + '</div>';
      }
      var opts = [['', 'Ikut jabatan utama'], ['barber', 'Barber'], ['admin', 'Kasir'], ['manager', 'Manager']];
      return '<div class="form-group"><div class="form-label">Peran per Cabang</div><div class="br-role-list">' + list.map(function(br) {
        return '<label class="br-role-row"><span>' + escapeHtml(br.name) + (br.is_active ? '' : ' (nonaktif)') + '</span>' +
          '<select class="form-control" data-branch="' + escapeHtml(br.id) + '">' + opts.map(function(o) {
            return '<option value="' + o[0] + '"' + ((cur[br.id] || '') === o[0] ? ' selected' : '') + '>' + o[1] + '</option>';
          }).join('') + '</select></label>';
      }).join('') + '</div>' + note('Peran mengikuti cabang tempat staf bertugas hari itu (shift yang dibuka atau Jadwal Kerja). Staf yang diberi peran di sini hanya bisa mengelola data cabang tempatnya bertugas.') + '</div>';
    }
    function branchRolesChipsHtml(barberId) {
      var m = staffBranchRolesOf(barberId);
      return Object.keys(m).map(function(k) {
        return '<span class="badge badge-blue" style="margin:4px 4px 0 0;">' + escapeHtml(staffRoleLabel(m[k]) + ' di ' + getBranchName(k)) + '</span>';
      }).join('');
    }
    // peran yang dipilih di formulir; null bila tidak ditampilkan atau tidak berubah
    function changedBranchRoles(barberId) {
      var sels = Array.prototype.slice.call(document.querySelectorAll('.br-role-list select'));
      var cur = staffBranchRolesOf(barberId);
      if (!sels.some(function(s) { return s.value !== (cur[s.dataset.branch] || ''); })) return null;
      return sels.filter(function(s) { return s.value; }).map(function(s) { return { branch_id: s.dataset.branch, role: s.value }; });
    }

    function submitBarberForm(event, barberId, userId) {
      event.preventDefault();
      var payload = {
        id: barberId || '',
        user_id: userId || '',
        name: document.getElementById('brbName').value,
        staff_role: document.getElementById('brbStaffRole').value,
        branch_id: (document.getElementById('brbBranch') || {}).value || '',
        email: document.getElementById('brbEmail').value,
        password: document.getElementById('brbPass').value,
        base_salary: moneyVal('brbBaseSalary'),
        salary_protection: moneyVal('brbSalaryProtection'),
        daily_allowance: document.getElementById('brbDaily').value.trim() === '' ? '' : moneyVal('brbDaily'),
        commission_type: document.getElementById('brbCommType').value,
        commission_value: Number(document.getElementById('brbCommVal').value || 0),
        bonus_target: moneyVal('brbBonusTarget'),
        bonus_type: document.getElementById('brbBonusType').value,
        bonus_amount: Number(document.getElementById('brbBonusAmt').value || 0),
        status: document.getElementById('brbStatus').value
      };
      if (document.getElementById('brbStart')) payload.start_month = document.getElementById('brbStart').value;
      if (document.getElementById('brbPayMonth')) payload.pay_month = document.getElementById('brbPayMonth').value;
      var roles = barberId ? changedBranchRoles(barberId) : null;
      closeModal();
      APP_STATE.payrollCache = null;
      showLoading('Menyimpan data staff...');
      google.script.run
        .withSuccessHandler(function(r) {
          if (!roles) { showToast('success', r.message); refreshAllData(false); return; }
          google.script.run
            .withSuccessHandler(function(r2) { showToast('success', r2.message); refreshAllData(false); })
            .withFailureHandler(function(err) {
              // data staf sudah tersimpan, hanya perannya yang gagal
              refreshAllData(false);
              handleServerError(err);
            })
            .saveStaffBranchRoles(APP_STATE.authToken, barberId, roles);
        })
        .withFailureHandler(handleServerError)
        .saveBarber(APP_STATE.authToken, payload);
    }

    function changeBarberStatus(id, status) {
      showLoading('Mengubah status...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .updateBarberStatus(APP_STATE.authToken, id, status);
    }

    function confirmDeleteBarber(id) {
      Swal.fire({
        title: 'Hapus Data Staff?', icon: 'warning', showCancelButton: true, confirmButtonColor: '#C2412F',
        confirmButtonText: 'Ya, hapus', cancelButtonText: 'Batal',
        text: 'Jika staf ini sudah punya riwayat (transaksi, shift, bon, atau booking), datanya diarsipkan: tidak muncul lagi di daftar, tetapi riwayat dan laporannya tetap utuh.'
      }).then(function(res) {
        if (res.isConfirmed) {
          showLoading('Menghapus...');
          google.script.run
            .withSuccessHandler(showDeleteResult)
            .withFailureHandler(handleServerError)
            .deleteBarber(APP_STATE.authToken, id);
        }
      });
    }

    /* =========================================================================
       7. MODUL LAYANAN (SERVICES - KHUSUS OWNER)
       ========================================================================= */
    function renderServicesPage() {
      var rows = APP_STATE.data.services.map(function(s) {
        return '<tr>' +
          '<td><strong>' + escapeHtml(s.name) + '</strong></td>' +
          '<td><span class="badge badge-gray">' + escapeHtml(s.category) + '</span></td>' +
          '<td>' + s.duration_minutes + ' menit' + (s.booking_duration_minutes != null && s.booking_duration_minutes !== '' ? '<div style="font-size:0.75rem;color:var(--primary);font-weight:700;">Booking: ' + s.booking_duration_minutes + ' menit</div>' : '') + '</td>' +
          '<td><strong>' + formatRupiah(s.price) + '</strong>' + (s.booking_price != null && s.booking_price !== '' ? '<div style="font-size:0.75rem;color:var(--primary);font-weight:700;">Booking: ' + formatRupiah(s.booking_price) + '</div>' : '') + '</td>' +
          '<td><span class="badge ' + (s.is_active ? 'badge-green' : 'badge-red') + '">' + (s.is_active ? 'Aktif' : 'Nonaktif') + '</span></td>' +
          '<td>' +
            '<div style="display:flex;gap:6px;">' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="openServiceModal(\'' + s.id + '\')">Edit</button>' +
              '<button type="button" class="btn btn-danger btn-sm" onclick="confirmDeleteService(\'' + s.id + '\')">Hapus</button>' +
            '</div>' +
          '</td>' +
        '</tr>';
      }).join('');

      var html =
        '<div class="card">' +
          '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;">' +
            '<h3 style="font-size:1.05rem;font-weight:800;">Daftar Katalog Layanan Barbershop</h3>' +
            '<button type="button" class="btn btn-primary btn-sm" onclick="openServiceModal()"><i data-lucide="plus" style="width:15px;height:15px;"></i> Tambah Layanan</button>' +
          '</div>' +
          '<div class="table-responsive">' +
            '<table class="data-table">' +
              '<thead><tr><th>Nama Layanan</th><th>Kategori</th><th>Estimasi Durasi</th><th>Harga</th><th>Status</th><th>Aksi</th></tr></thead>' +
              '<tbody>' + (rows || '<tr><td colspan="6" style="text-align:center;padding:24px;">Belum ada layanan.</td></tr>') + '</tbody>' +
            '</table>' +
          '</div>' +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;
    }

    function openServiceModal(srvId) {
      var s = srvId ? APP_STATE.data.services.find(function(x) { return x.id === srvId; }) : null;
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">' + (s ? 'Edit Layanan' : 'Tambah Layanan Baru') + '</h3>' +
        '<form onsubmit="submitServiceForm(event, \'' + (s ? s.id : '') + '\')">' +
          '<div class="form-group"><label class="form-label">Nama Layanan</label><input type="text" id="srvName" class="form-control" value="' + escapeHtml(s ? s.name : '') + '" required></div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Kategori</label><input type="text" id="srvCat" class="form-control" value="' + escapeHtml(s ? s.category : 'Haircut') + '" required></div>' +
            '<div class="form-group"><label class="form-label">Durasi (Menit)</label><input type="number" min="5" id="srvDur" class="form-control" value="' + (s ? s.duration_minutes : 45) + '" required></div>' +
          '</div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Harga (Rp)</label><input type="number" min="0" id="srvPrice" class="form-control" value="' + (s ? s.price : 65000) + '" required></div>' +
            '<div class="form-group"><label class="form-label">Status</label>' +
              '<select id="srvActive" class="form-control">' +
                '<option value="true" ' + (!s || s.is_active ? 'selected' : '') + '>Aktif</option>' +
                '<option value="false" ' + (s && !s.is_active ? 'selected' : '') + '>Nonaktif</option>' +
              '</select>' +
            '</div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">Durasi Khusus Booking (menit) - opsional</label>' +
            '<input type="number" min="5" max="600" id="srvBookDur" class="form-control" placeholder="Kosongkan jika sama dengan durasi biasa" value="' + (s && s.booking_duration_minutes != null ? s.booking_duration_minutes : '') + '">' +
            '<div style="font-size:0.75rem;color:var(--text-muted);margin-top:4px;">Jadwal barber akan terblokir selama durasi ini saat ada booking.</div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">Harga Khusus Booking (Rp) - opsional</label>' +
            '<input type="number" min="0" id="srvBookPrice" class="form-control" placeholder="Kosongkan jika sama dengan harga biasa" value="' + (s && s.booking_price != null ? s.booking_price : '') + '">' +
            '<div style="font-size:0.75rem;color:var(--text-muted);margin-top:4px;">Dipakai untuk booking (online maupun manual). Harga terkunci saat booking dibuat.</div>' +
          '</div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Layanan</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function submitServiceForm(event, srvId) {
      event.preventDefault();
      var payload = {
        id: srvId || '',
        name: document.getElementById('srvName').value,
        category: document.getElementById('srvCat').value,
        duration_minutes: Number(document.getElementById('srvDur').value),
        price: Number(document.getElementById('srvPrice').value),
        booking_price: document.getElementById('srvBookPrice').value === '' ? null : Number(document.getElementById('srvBookPrice').value),
        booking_duration_minutes: document.getElementById('srvBookDur').value === '' ? null : Number(document.getElementById('srvBookDur').value),
        is_active: document.getElementById('srvActive').value === 'true'
      };
      closeModal();
      showLoading('Menyimpan layanan...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveService(APP_STATE.authToken, payload);
    }

    function confirmDeleteService(id) {
      Swal.fire({ title: 'Hapus Layanan?', icon: 'warning', showCancelButton: true, confirmButtonColor: '#C2412F' }).then(function(res) {
        if (res.isConfirmed) {
          showLoading('Menghapus...');
          google.script.run
            .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
            .withFailureHandler(handleServerError)
            .deleteService(APP_STATE.authToken, id);
        }
      });
    }

    /* =========================================================================
       8. MODUL PRODUK & STOK (PRODUCTS - KHUSUS OWNER)
       ========================================================================= */
    function stockBadge(p, branchId, label) {
      var low = isLowStock(p, branchId);
      return '<span class="badge ' + (low ? 'badge-red' : 'badge-green') + '">' + (label ? escapeHtml(label) + ': ' : '') + productStock(p, branchId) + ' pcs' + (low ? ' (Menipis)' : '') + '</span>';
    }
    // cabang nonaktif yang masih menyimpan stok tetap ditampilkan agar stoknya bisa dipindahkan
    function inactiveStockBranches(p) {
      if (!APP_STATE.data.productStocks) return [];
      return (APP_STATE.data.branches || []).filter(function(b) { return b.is_active === false && productStock(p, b.id) > 0; });
    }
    function stockCellHtml(p) {
      var act = getActiveBranches(), f = activeBranchFilter() || (APP_STATE.data.productStocks && act.length === 1 ? act[0].id : '');
      var idle = (APP_STATE.currentUser || {}).role === 'owner' ? inactiveStockBranches(p) : [];
      var html = f || !isMultiStock() ? stockBadge(p, f)
        : '<div style="font-size:0.78rem;font-weight:700;">Total ' + p.stock + ' pcs</div>' + act.map(function(b) { return stockBadge(p, b.id, b.name); }).join('');
      html += idle.map(function(b) { return '<span class="badge badge-gray">' + escapeHtml(b.name) + ' (nonaktif): ' + productStock(p, b.id) + ' pcs</span>'; }).join('');
      return '<div style="display:flex;flex-direction:column;align-items:flex-start;gap:4px;">' + html + '</div>';
    }
    function canTransferStock(p) {
      return (APP_STATE.currentUser || {}).role === 'owner' && (isMultiStock() || (getActiveBranches().length > 0 && inactiveStockBranches(p).length > 0));
    }

    function renderProductsPage() {
      var rows = APP_STATE.data.products.map(function(p) {
        var isUnlimited = isUnlimitedProduct(p);
        var stockDisplay = isUnlimited ? '<span class="badge badge-green">Tak Terbatas</span>' : stockCellHtml(p);
        return '<tr>' +
          '<td><strong>' + escapeHtml(p.name) + '</strong></td>' +
          '<td>' + escapeHtml(p.category) + '</td>' +
          '<td>' + formatRupiah(p.cost_price) + '</td>' +
          '<td><strong>' + formatRupiah(p.sell_price) + '</strong></td>' +
          '<td>' + (Number(p.commission_value) > 0 ? (p.commission_type === 'percent' ? Number(p.commission_value) + '%' : formatRupiah(p.commission_value)) : '-') + '</td>' +
          '<td>' + stockDisplay + '</td>' +
          '<td>' +
            '<div style="display:flex;flex-wrap:wrap;gap:6px;">' +
              (!isUnlimited ? '<button type="button" class="btn btn-soft btn-sm" onclick="promptAdjustStock(\'' + p.id + '\')">+ Stok</button>' : '') +
              (!isUnlimited && canTransferStock(p) ? '<button type="button" class="btn btn-soft btn-sm" onclick="openTransferStock(\'' + p.id + '\')">Pindah</button>' : '') +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="openProductModal(\'' + p.id + '\')">Edit</button>' +
              '<button type="button" class="btn btn-danger btn-sm" onclick="confirmDeleteProduct(\'' + p.id + '\')">Hapus</button>' +
            '</div>' +
          '</td>' +
        '</tr>';
      }).join('');

      var html =
        '<div class="card">' +
          '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;">' +
            '<h3 style="font-size:1.05rem;font-weight:800;">Inventaris Produk Ritel Barbershop</h3>' +
            '<button type="button" class="btn btn-primary btn-sm" onclick="openProductModal()"><i data-lucide="plus" style="width:15px;height:15px;"></i> Tambah Produk</button>' +
          '</div>' +
          '<div class="table-responsive">' +
            '<table class="data-table">' +
              '<thead><tr><th>Produk</th><th>Kategori</th><th>Harga Modal</th><th>Harga Jual</th><th>Komisi</th><th>Stok</th><th>Aksi</th></tr></thead>' +
              '<tbody>' + (rows || '<tr><td colspan="7" style="text-align:center;padding:24px;">Belum ada produk.</td></tr>') + '</tbody>' +
            '</table>' +
          '</div>' +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;
    }

    function openProductModal(prodId) {
      var p = prodId ? APP_STATE.data.products.find(function(x) { return x.id === prodId; }) : null;
      var isUnlimited = p ? isUnlimitedProduct(p) : false;
      var brs = editableStockBranches(), multi = isMultiStock();
      var lockUnlimited = multi && (APP_STATE.currentUser || {}).role !== 'owner';
      var minField = '<div class="form-group"><label class="form-label">Batas Stok Minimum' + (multi ? ' (tiap cabang)' : '') + '</label><input type="number" min="0" id="prdMin" class="form-control" value="' + (p ? p.min_stock : 5) + '"></div>';
      var stockFields = brs.length
        ? brs.map(function(b) {
            var v = isUnlimited ? 0 : (p ? productStock(p, b.id) : (multi ? 0 : 10));
            return '<div class="form-group"><label class="form-label">Stok' + (multi ? ' di ' + escapeHtml(b.name) : ' Saat Ini') + '</label>' +
              '<input type="number" min="0" step="1" class="form-control prd-stock" data-branch="' + b.id + '" data-old="' + (p && !isUnlimited ? v : '') + '" value="' + v + '"></div>';
          }).join('')
        : (multi ? '' : '<div class="form-group"><label class="form-label">Stok Saat Ini</label><input type="number" min="0" id="prdStock" class="form-control" value="' + (isUnlimited ? 10 : (p ? p.stock : 10)) + '"></div>');
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">' + (p ? 'Edit Produk' : 'Tambah Produk Baru') + '</h3>' +
        '<form onsubmit="submitProductForm(event, \'' + (p ? p.id : '') + '\')">' +
          '<div class="form-group"><label class="form-label">Nama Produk</label><input type="text" id="prdName" class="form-control" value="' + escapeHtml(p ? p.name : '') + '" required></div>' +
          '<div class="form-group"><label class="form-label">Kategori</label><input type="text" id="prdCat" class="form-control" value="' + escapeHtml(p ? p.category : 'Styling') + '" required></div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Harga Modal (Rp)</label><input type="number" min="0" id="prdCost" class="form-control" value="' + (p ? p.cost_price : 40000) + '" required></div>' +
            '<div class="form-group"><label class="form-label">Harga Jual (Rp)</label><input type="number" min="0" id="prdSell" class="form-control" value="' + (p ? p.sell_price : 85000) + '" required></div>' +
          '</div>' +
          '<div class="form-group">' +
            '<label style="display:flex;align-items:center;gap:8px;cursor:pointer;font-weight:600;margin-bottom:8px;">' +
              '<input type="checkbox" id="prdUnlimited" ' + (isUnlimited ? 'checked ' : '') + (lockUnlimited ? 'disabled title="Hanya Owner yang bisa mengubahnya" ' : '') + ' onchange="document.getElementById(\'stockWrapper\').style.display = this.checked ? \'none\' : \'block\'"> Stok Tak Terbatas (Unlimited)' +
            '</label>' +
          '</div>' +
          '<div id="stockWrapper" style="display:' + (isUnlimited ? 'none' : 'block') + ';">' +
            '<div class="grid-2">' +
              stockFields + minField +
            '</div>' +
          '</div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Tipe Komisi Produk</label><select id="prdCommType" class="form-control">' +
              '<option value="fixed"' + (p && p.commission_type === 'percent' ? '' : ' selected') + '>Nominal per pcs (Rp)</option>' +
              '<option value="percent"' + (p && p.commission_type === 'percent' ? ' selected' : '') + '>Persentase (%)</option></select></div>' +
            '<div class="form-group"><label class="form-label">Nilai Komisi</label><input type="number" min="0" step="any" id="prdCommVal" class="form-control" value="' + Number((p && p.commission_value) || 0) + '"></div>' +
          '</div>' +
          '<div style="font-size:0.75rem;color:var(--text-muted);margin:-6px 0 14px;">Untuk barber yang menjual (kasir tidak dapat). Isi 0 jika tanpa komisi. Persen dihitung dari harga setelah diskon.</div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Produk</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function submitProductForm(event, prodId) {
      event.preventDefault();
      var isUnlimited = document.getElementById('prdUnlimited').checked;
      var commType = document.getElementById('prdCommType').value, commVal = Number(document.getElementById('prdCommVal').value || 0);
      if (commType === 'percent' && commVal > 100) { showToast('warning', 'Komisi produk maksimal 100%.'); return; }
      if (commType === 'fixed' && commVal > Number(document.getElementById('prdSell').value)) { showToast('warning', 'Komisi produk tidak boleh melebihi harga jual.'); return; }
      var payload = {
        commission_type: commType,
        commission_value: commVal,
        id: prodId || '',
        name: document.getElementById('prdName').value,
        sku: '',
        category: document.getElementById('prdCat').value,
        cost_price: Number(document.getElementById('prdCost').value),
        sell_price: Number(document.getElementById('prdSell').value),
        is_unlimited: isUnlimited,
        min_stock: isUnlimited ? 0 : Number(document.getElementById('prdMin').value),
        is_active: true
      };
      var single = document.getElementById('prdStock');
      if (isUnlimited) payload.stock = 999999;
      else if (single) payload.stock = Number(single.value);
      else {
        // hanya cabang yang angkanya diubah, agar penjualan yang baru terjadi di cabang lain tidak tertimpa
        payload.stocks = Array.prototype.filter.call(document.querySelectorAll('.prd-stock'), function(i) { return i.value !== i.getAttribute('data-old'); })
          .map(function(i) { return { branch_id: i.getAttribute('data-branch'), stock: Number(i.value || 0) }; });
      }
      closeModal();
      showLoading('Menyimpan produk...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveProduct(APP_STATE.authToken, payload);
    }

    function stockModalHtml(title, p, fields, submit, button) {
      return '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">' + title + '</h3>' +
        '<p style="font-size:0.85rem;color:var(--text-muted);margin-bottom:14px;">' + escapeHtml(p.name) + '</p>' +
        '<form onsubmit="' + submit + '(event, \'' + p.id + '\')">' + fields +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">' + button + '</button>' +
          '</div>' +
        '</form>';
    }
    function stockOptions(p, list, selected) {
      return list.map(function(b) {
        return '<option value="' + b.id + '"' + (b.id === selected ? ' selected' : '') + '>' + escapeHtml(b.name) + ' (stok ' + productStock(p, b.id) + ')</option>';
      }).join('');
    }

    function promptAdjustStock(prodId) {
      var p = APP_STATE.data.products.find(function(x) { return x.id === prodId; });
      if (!p) return;
      var brs = editableStockBranches(), cur = activeBranchFilter();
      if (isMultiStock() && !brs.length) { showToast('warning', 'Akun Anda belum ditugaskan ke cabang. Hubungi Owner.'); return; }
      openModal(stockModalHtml('Tambah / Kurangi Stok', p,
        (brs.length && isMultiStock()
          ? '<div class="form-group"><label class="form-label" for="adjBranch">Cabang</label><select id="adjBranch" class="form-control" required>' +
              (brs.length > 1 && !cur ? '<option value="">-- Pilih cabang --</option>' : '') + stockOptions(p, brs, cur) + '</select></div>'
          : '') +
        '<div class="form-group"><label class="form-label" for="adjQty">Jumlah (minus untuk mengurangi)</label><input type="number" step="1" id="adjQty" class="form-control" value="5" required></div>',
        'submitAdjustStock', 'Simpan Stok'));
    }
    function submitAdjustStock(event, prodId) {
      event.preventDefault();
      var br = document.getElementById('adjBranch'), qty = Number(document.getElementById('adjQty').value);
      if (!qty) { showToast('warning', 'Isi jumlah stok yang ditambah atau dikurangi.'); return; }
      var branchId = br ? br.value : '';
      closeModal();
      showLoading('Memperbarui stok...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .adjustProductStock(APP_STATE.authToken, prodId, qty, qty > 0 ? 'Restock manual' : 'Pengurangan manual', branchId);
    }

    function openTransferStock(prodId) {
      var p = APP_STATE.data.products.find(function(x) { return x.id === prodId; });
      if (!p) return;
      var from = (APP_STATE.data.branches || []).filter(function(b) { return productStock(p, b.id) > 0; });
      if (!from.length) { showToast('warning', 'Belum ada stok yang bisa dipindahkan.'); return; }
      openModal(stockModalHtml('Pindah Stok Antar Cabang', p,
        '<div class="form-group"><label class="form-label" for="trfFrom">Dari cabang</label><select id="trfFrom" class="form-control" required>' + stockOptions(p, from, APP_STATE.branchFilter) + '</select></div>' +
        '<div class="form-group"><label class="form-label" for="trfTo">Ke cabang</label><select id="trfTo" class="form-control" required><option value="">-- Pilih cabang --</option>' + stockOptions(p, getActiveBranches(), '') + '</select></div>' +
        '<div class="form-group"><label class="form-label" for="trfQty">Jumlah</label><input type="number" min="1" step="1" id="trfQty" class="form-control" value="1" required></div>',
        'submitTransferStock', 'Pindahkan'));
    }
    function submitTransferStock(event, prodId) {
      event.preventDefault();
      var p = APP_STATE.data.products.find(function(x) { return x.id === prodId; });
      var from = document.getElementById('trfFrom').value, to = document.getElementById('trfTo').value, qty = Number(document.getElementById('trfQty').value);
      if (from === to) { showToast('warning', 'Cabang asal dan tujuan tidak boleh sama.'); return; }
      if (qty > productStock(p, from)) { showToast('warning', 'Stok di ' + getBranchName(from) + ' hanya ' + productStock(p, from) + '.'); return; }
      closeModal();
      showLoading('Memindahkan stok...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .transferProductStock(APP_STATE.authToken, prodId, from, to, qty);
    }

    function confirmDeleteProduct(id) {
      Swal.fire({ title: 'Hapus Produk?', icon: 'warning', showCancelButton: true, confirmButtonColor: '#C2412F' }).then(function(res) {
        if (res.isConfirmed) {
          showLoading('Menghapus...');
          google.script.run
            .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
            .withFailureHandler(handleServerError)
            .deleteProduct(APP_STATE.authToken, id);
        }
      });
    }

    /* =========================================================================
       9. MODUL KOMISI, PROTEKSI GAJI & BONUS (OWNER & BARBER)
       ========================================================================= */
    function payrollTabsHtml() {
      var v = APP_STATE.payrollView || 'month';
      return '<div class="pr-tabs">' +
        '<button type="button" class="' + (v === 'month' ? 'on' : '') + '" onclick="setPayrollView(\'month\')">Gaji Bulanan</button>' +
        '<button type="button" class="' + (v === 'range' ? 'on' : '') + '" onclick="setPayrollView(\'range\')">Rekap per Tanggal</button>' +
      '</div>';
    }
    function setPayrollView(v) { APP_STATE.payrollView = v; renderActivePage(); }

    function renderCommissionsPage() {
      var me = APP_STATE.currentUser || {};
      var cur = (APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10)).slice(0, 7);
      if (!APP_STATE.payrollMonth) APP_STATE.payrollMonth = cur;
      var month = APP_STATE.payrollMonth;
      if (APP_STATE.payrollView === 'range') { renderCommissionRecap(); return; }

      var html = payrollTabsHtml() +
        '<div class="card" style="margin-bottom:16px;">' +
          '<div class="pr-head">' +
            '<div><div class="pr-eyebrow">Periode gaji</div><div class="pr-month">' + escapeHtml(payrollMonthLabel(month)) + '</div></div>' +
            '<div class="pr-nav">' +
              '<button type="button" class="square-btn" style="width:42px;height:42px;" onclick="shiftPayrollMonth(-1)" aria-label="Bulan sebelumnya"><i data-lucide="chevron-left" style="width:18px;height:18px;"></i></button>' +
              '<input type="month" class="form-control" style="width:auto;min-height:42px;" value="' + month + '" max="' + cur + '" onchange="setPayrollMonth(this.value)">' +
              '<button type="button" class="square-btn" style="width:42px;height:42px;' + (month >= cur ? 'opacity:.4;' : '') + '" onclick="shiftPayrollMonth(1)" ' + (month >= cur ? 'disabled' : '') + ' aria-label="Bulan berikutnya"><i data-lucide="chevron-right" style="width:18px;height:18px;"></i></button>' +
            '</div>' +
          '</div>' +
          '<details class="pr-how"><summary><i data-lucide="info" style="width:14px;height:14px;"></i> Cara perhitungan gaji</summary><div class="pr-note">Gaji per bulan = gaji pokok + komisi layanan + komisi produk + tambahan proteksi gaji + bonus target + uang harian absensi (jika Absensi dinyalakan; tidak ikut bagi hasil). Bon memotong gaji dari gabungan semua cabang; kalau bon lebih besar dari gaji, sisanya dipotong bulan berikutnya. Perubahan gaji pokok, gaji harian, proteksi, dan bonus di Data Barber tidak mengubah bulan yang sudah lewat, kecuali Owner memilih bulan berlakunya. Komisi layanan ikut terpotong diskon & tukar poin (minimal Rp10.000 per layanan). Komisi produk diatur di menu Produk, untuk barber yang menjual; tidak dihitung dalam proteksi gaji dan target bonus. Proteksi hanya berlaku jika Owner mencentang "Masuk kerja penuh" untuk staf tersebut. Transaksi void tidak dihitung.</div></details>' +
        '</div>' +
        '<div id="payrollBody"><div class="card" style="text-align:center;color:var(--text-muted);padding:32px;">Menghitung gaji ' + escapeHtml(payrollMonthLabel(month)) + '...</div></div>';
      document.getElementById('mainContent').innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();

      if (APP_STATE.payrollCache && APP_STATE.payrollCache.month === month) drawPayroll(APP_STATE.payrollCache.rows);
      google.script.run
        .withSuccessHandler(function(rows) {
          APP_STATE.payrollCache = { month: month, rows: rows || [] };
          if (APP_STATE.activePage === 'commissions' && APP_STATE.payrollMonth === month) drawPayroll(rows || []);
        })
        .withFailureHandler(function(err) {
          var box = document.getElementById('payrollBody');
          if (box) box.innerHTML = '<div class="card" style="color:var(--danger);">Gagal menghitung gaji: ' + escapeHtml((err && err.message) || String(err)) + '</div>';
        })
        .getPayroll(APP_STATE.authToken, month);
    }

    /* ---------- Isian rupiah dengan titik ribuan ---------- */
    function moneyText(n) { return Math.max(0, Math.round(Number(n || 0))).toLocaleString('id-ID'); }
    function moneyInput(el) {
      var fromEnd = el.value.slice(el.selectionEnd == null ? el.value.length : el.selectionEnd).replace(/\D/g, '').length;
      var d = el.value.replace(/\D/g, '').slice(0, 12);
      el.value = d ? Number(d).toLocaleString('id-ID') : '';
      var pos = el.value.length;
      while (fromEnd > 0 && pos > 0) { pos--; if (/\d/.test(el.value.charAt(pos))) fromEnd--; }
      try { el.setSelectionRange(pos, pos); } catch (e) {}
    }
    function moneyVal(id) { return Number(String((document.getElementById(id) || {}).value || '').replace(/\D/g, '') || 0); }

    /* ---------- Rekap komisi per rentang tanggal (hanya tampilan; gaji tetap per bulan) ---------- */
    function recapAddDays(d, n) {
      var x = new Date(d + 'T00:00:00Z'); x.setUTCDate(x.getUTCDate() + n);
      return x.toISOString().slice(0, 10);
    }
    function setRecapPreset(p) {
      var today = APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10);
      var r = { preset: p, from: today, to: today };
      if (p === 'week') r.from = recapAddDays(today, -6);
      else if (p === 'month') r.from = today.slice(0, 8) + '01';
      else if (p === 'prevweek') {
        var dow = new Date(today + 'T00:00:00Z').getUTCDay();          // 0 = Minggu
        var monday = recapAddDays(today, -((dow + 6) % 7));
        r.from = recapAddDays(monday, -7); r.to = recapAddDays(monday, -1);
      }
      APP_STATE.payrollRange = r;
      renderActivePage();
    }
    function setRecapDate(which, val) {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(val || '')) return;
      var r = APP_STATE.payrollRange; r.preset = 'custom'; r[which] = val;
      if (r.from > r.to) { if (which === 'from') r.to = val; else r.from = val; }
      renderActivePage();
    }
    function commissionRecapData(from, to) {
      var d = APP_STATE.data, me = APP_STATE.currentUser || {};
      var role = me.role, own = getMyStaffRow();
      var scopeBranch = role === 'owner' ? (APP_STATE.branchFilter || '') : (role === 'manager' && payrollCanPay() ? getHomeBranchId() : '');
      var onlyMe = role !== 'owner' && !payrollCanPay();
      var okBranch = function(br) { return !scopeBranch || (br || '') === scopeBranch; };
      var okStaff = function(id) { return id && (!onlyMe || (own && id === own.id)); };
      var inR = function(v) { v = String(v || '').slice(0, 10); return v >= from && v <= to; };
      var st = {};
      var get = function(id) {
        if (!st[id]) st[id] = { id: id, count: 0, omzet: 0, comm: 0, pcomm: 0, pqty: 0, tip: 0, days: {}, br: {} };
        return st[id];
      };
      var brOf = function(s, br) { br = br || ''; if (!s.br[br]) s.br[br] = { count: 0, comm: 0, pcomm: 0, omzet: 0, tip: 0 }; return s.br[br]; };
      var trx = {};
      (d.transactions || []).forEach(function(t) {
        if (t.status === 'paid' && inR(t.created_at) && okBranch(t.branch_id)) trx[t.id] = t;
      });
      (d.transactionItems || []).forEach(function(i) {
        var t = trx[i.transaction_id];
        if (!t || !okStaff(i.barber_id)) return;
        var s = get(i.barber_id), b = brOf(s, t.branch_id), c = Number(i.commission_amount || 0);
        s.comm += c; b.comm += c;
        if (i.item_type === 'service') {
          var q = Number(i.qty || 1), o = Number(i.subtotal || 0);
          s.count += q; s.omzet += o; b.count += q; b.omzet += o;
        } else {
          s.pcomm += c; b.pcomm += c; s.pqty += Number(i.qty || 1);
        }
      });
      Object.keys(trx).forEach(function(id) {
        var t = trx[id];
        var tips = Array.isArray(t.tips) && t.tips.length ? t.tips
          : (Number(t.tip_amount || 0) > 0 && t.tip_barber_id ? [{ barber_id: t.tip_barber_id, amount: t.tip_amount }] : []);
        tips.forEach(function(tp) {
          if (!okStaff(tp.barber_id)) return;
          var s = get(tp.barber_id), a = Number(tp.amount || 0);
          s.tip += a; brOf(s, t.branch_id).tip += a;
        });
      });
      (d.barberShifts || []).forEach(function(sh) {
        if (!inR(sh.shift_date) || !okBranch(sh.branch_id) || !okStaff(sh.barber_id)) return;
        get(sh.barber_id).days[sh.shift_date] = 1;
      });
      return Object.keys(st).map(function(k) { var s = st[k]; s.dayCount = Object.keys(s.days).length; return s; })
        .sort(function(a, b) { return b.comm - a.comm || String(getBarberName(a.id)).localeCompare(String(getBarberName(b.id))); });
    }
    function renderCommissionRecap() {
      var today = APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10);
      if (!APP_STATE.payrollRange) APP_STATE.payrollRange = { preset: 'week', from: recapAddDays(today, -6), to: today };
      var r = APP_STATE.payrollRange, from = r.from, to = r.to;
      if (!historyReady(from)) return;
      var shiftMin = recapAddDays(today, -62);
      var rows = commissionRecapData(from, to);
      var tot = rows.reduce(function(a, s) { a.count += s.count; a.omzet += s.omzet; a.comm += s.comm; a.pcomm += s.pcomm; a.pqty += s.pqty; a.tip += s.tip; return a; }, { count: 0, omzet: 0, comm: 0, pcomm: 0, pqty: 0, tip: 0 });
      // comm = seluruh komisi (layanan + produk); pcomm = bagian komisi produk
      var stats = function(x) {
        return [['Layanan', x.count], ['Omzet jasa', formatRupiah(x.omzet)], ['Komisi layanan', formatRupiah(x.comm - x.pcomm)],
          ['Komisi produk', formatRupiah(x.pcomm)], ['Produk terjual', x.pqty], ['Tip', formatRupiah(x.tip)]].map(function(c) {
          return '<div><span>' + c[0] + '</span><b>' + c[1] + '</b></div>';
        }).join('');
      };
      var pbtn = function(id, label) {
        return '<button type="button" class="btn ' + (r.preset === id ? 'btn-primary' : 'btn-secondary') + ' btn-sm" onclick="setRecapPreset(\'' + id + '\')">' + label + '</button>';
      };
      var multi = getActiveBranches().length > 1;
      var cards = rows.map(function(s) {
        var brKeys = Object.keys(s.br);
        var brLine = multi && brKeys.length > 1 ? '<div class="rk-br">' + brKeys.map(function(k) {
          var b = s.br[k];
          return '<div><span><i data-lucide="map-pin" style="width:11px;height:11px;vertical-align:-1px;"></i> ' + escapeHtml(getBranchName(k)) + ' &middot; ' + b.count + ' layanan</span><span>komisi layanan <b>' + formatRupiah(b.comm - b.pcomm) + '</b>' + (b.pcomm ? ' + produk <b>' + formatRupiah(b.pcomm) + '</b>' : '') + (b.tip ? ' + tip <b>' + formatRupiah(b.tip) + '</b>' : '') + '</span></div>';
        }).join('') + '</div>' : '';
        return '<div class="card" style="padding:14px 16px;">' +
          '<div class="rk-row"><div style="display:flex;align-items:center;gap:10px;min-width:0;">' +
            '<div class="rk-av">' + escapeHtml(String(getBarberName(s.id)).charAt(0).toUpperCase()) + '</div>' +
            '<div style="min-width:0;"><div style="font-weight:800;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">' + escapeHtml(getBarberName(s.id)) + '</div>' +
            '<div style="font-size:0.74rem;color:var(--text-muted);">' + (from < shiftMin ? 'hari kerja: data 2 bulan terakhir' : s.dayCount + ' hari kerja') + '</div></div></div>' +
            '<div style="text-align:right;flex:0 0 auto;"><div style="font-size:0.68rem;color:var(--text-muted);">Komisi + tip</div><div style="font-weight:800;color:var(--primary);">' + formatRupiah(s.comm + s.tip) + '</div></div>' +
          '</div>' +
          '<div class="rk-stats">' +
            stats(s) +
          '</div>' + brLine +
        '</div>';
      }).join('');
      var html = payrollTabsHtml() +
        '<div class="card" style="margin-bottom:14px;">' +
          '<div class="pr-eyebrow">Rekap komisi</div>' +
          '<div class="pr-month">' + escapeHtml(formatRecapDate(from)) + (from !== to ? ' &ndash; ' + escapeHtml(formatRecapDate(to)) : '') + '</div>' +
          '<div class="rk-presets">' +
            pbtn('today', 'Hari Ini') + pbtn('week', '7 Hari') + pbtn('prevweek', 'Minggu Lalu') + pbtn('month', 'Bulan Ini') +
          '</div>' +
          '<div class="rk-range">' +
            '<div><label for="rkFrom">Dari</label><input id="rkFrom" type="date" class="form-control" value="' + from + '" max="' + today + '" onchange="setRecapDate(\'from\', this.value)"></div>' +
            '<div><label for="rkTo">Sampai</label><input id="rkTo" type="date" class="form-control" value="' + to + '" max="' + today + '" onchange="setRecapDate(\'to\', this.value)"></div>' +
          '</div>' +
          '<details class="pr-how"><summary><i data-lucide="info" style="width:14px;height:14px;"></i> Tentang rekap ini</summary><div class="pr-note">Rekap ini hanya untuk melihat komisi layanan, komisi produk, omzet jasa, tip, dan hari kerja pada rentang tanggal yang dipilih. Gaji pokok, proteksi, bonus, potongan bon, dan pembayaran gaji tetap dihitung per bulan di tab Gaji Bulanan. Transaksi void tidak dihitung.</div></details>' +
        '</div>' +
        '<div class="rk-hero">' +
          '<div class="lb">Total komisi + tip' + (rows.length ? ' &middot; ' + rows.length + ' staf' : '') + '</div>' +
          '<div class="vl">' + formatRupiah(tot.comm + tot.tip) + '</div>' +
          '<div class="grid">' +
            stats(tot) +
          '</div>' +
        '</div>' +
        '<div class="rk-staff">' + (cards || '<div class="card" style="text-align:center;color:var(--text-muted);padding:28px;">Belum ada layanan pada rentang tanggal ini.</div>') + '</div>';
      document.getElementById('mainContent').innerHTML = html;
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }
    function formatRecapDate(d) {
      var p = String(d || '').split('-');
      return p.length === 3 ? Number(p[2]) + ' ' + ID_MONTHS_FULL[Number(p[1]) - 1].slice(0, 3) + ' ' + p[0] : d;
    }

    var ID_MONTHS_FULL = ['Januari', 'Februari', 'Maret', 'April', 'Mei', 'Juni', 'Juli', 'Agustus', 'September', 'Oktober', 'November', 'Desember'];
    function payrollMonthLabel(m) {
      var p = String(m || '').split('-');
      return p.length === 2 ? ID_MONTHS_FULL[Number(p[1]) - 1] + ' ' + p[0] : m;
    }
    function setPayrollMonth(m) {
      var cur = (APP_STATE.data.serverDate || '').slice(0, 7);
      if (!/^\d{4}-\d{2}$/.test(m || '')) return;
      if (cur && m > cur) m = cur;
      APP_STATE.payrollMonth = m;
      renderActivePage();
    }
    function shiftPayrollMonth(d) {
      var p = APP_STATE.payrollMonth.split('-');
      var y = Number(p[0]), mo = Number(p[1]) + d;
      if (mo < 1) { mo = 12; y--; } else if (mo > 12) { mo = 1; y++; }
      setPayrollMonth(y + '-' + (mo < 10 ? '0' : '') + mo);
    }
    function payrollCanPay() {
      var r = (APP_STATE.currentUser || {}).role;
      return r === 'owner' || (r === 'manager' && hasModule('commissions'));
    }

    function drawPayroll(rows) {
      var box = document.getElementById('payrollBody');
      if (!box) return;
      var me = APP_STATE.currentUser || {};
      // server sudah memilih baris sesuai peran (manajer: cabangnya; barber: semua cabang miliknya)
      var f = me.role === 'owner' ? (APP_STATE.branchFilter || '') : '';
      var list = rows.filter(function(r) { return !f || !r.branch_id || r.branch_id === f; });
      var canPay = payrollCanPay();
      var month = APP_STATE.payrollMonth;

      var sumTotal = 0, sumPaid = 0, sumRemain = 0, sumWait = 0;
      list.forEach(function(r) { sumTotal += Number(r.net_total != null ? r.net_total : r.total); sumPaid += Number(r.paid); sumRemain += Number(r.remaining); sumWait += Number(r.recorded_unpaid || 0); });
      var own = getMyStaffRow(), open = APP_STATE.payrollOpen = APP_STATE.payrollOpen || {};
      // gaji manajer sendiri hanya dicatat Owner
      var payFor = function(id) { return canPay && (me.role === 'owner' || !own || own.id !== id); };

      var groupIds = [];
      list.forEach(function(r) { var k = r.branch_id || ''; if (groupIds.indexOf(k) === -1) groupIds.push(k); });
      var grouped = me.role === 'owner' && groupIds.length > 1;
      var cardHtml = function(r) {
        var remain = Number(r.remaining), total = Number(r.total);
        var status = Number(r.overpaid) > 0 ? '<span class="badge badge-red">Lebih bayar</span>'
          : Number(r.net_total != null ? r.net_total : total) <= 0 ? '<span class="badge badge-gray">' + (Number(r.advance) > 0 ? 'Habis untuk bon' : 'Tidak ada gaji') + '</span>'
          : (remain <= 0 && Number(r.recorded_unpaid) > 0 ? '<span class="badge badge-amber">Menunggu dibayar</span>'
          : remain <= 0 ? '<span class="badge badge-green">Lunas</span>'
          : (Number(r.paid) + Number(r.recorded_unpaid) > 0 ? '<span class="badge badge-amber">Sebagian</span>' : '<span class="badge badge-amber">Belum dibayar</span>'));
        var commRule = r.commission_type === 'percent' ? Number(r.commission_value || 0) + '%' : formatRupiah(r.commission_value) + '/layanan';
        var bonusRule = Number(r.bonus_amount_setting) > 0
          ? (r.bonus_type === 'percent' ? Number(r.bonus_amount_setting) + '% omzet' : formatRupiah(r.bonus_amount_setting)) +
            (Number(r.bonus_target) > 0 ? ' jika omzet ≥ ' + formatRupiah(r.bonus_target) : '') +
            (Number(r.branch_count || 1) > 1 ? ', porsi cabang ini' : '')
          : 'Tidak ada bonus';
        var key = payrollKey(r), due = remain + Number(r.recorded_unpaid || 0);
        return '<details class="card pr-card" ' + ((open[key] === undefined ? list.length === 1 : open[key]) ? 'open' : '') + ' data-key="' + escapeHtml(key) + '" ontoggle="APP_STATE.payrollOpen[this.dataset.key]=this.open">' +
          '<summary class="pr-top">' +
            '<span class="cs-av" style="width:42px;height:42px;">' + escapeHtml(String(r.name || '?').charAt(0).toUpperCase()) + '</span>' +
            '<div class="pr-id"><div class="pr-name">' + escapeHtml(r.name) + '</div>' +
              '<div class="pr-sub">' + (grouped ? '' : escapeHtml(r.branch_id ? getBranchName(r.branch_id) : 'Semua cabang') + ' &middot; ') + Number(r.service_count) + ' layanan &middot; omzet ' + formatRupiah(r.service_revenue) + '</div></div>' +
            '<div class="pr-amt"><b>' + formatRupiah(due > 0 ? due : (r.net_total != null ? r.net_total : total)) + '</b>' + status + '</div>' +
            '<i data-lucide="chevron-down" class="pr-chev"></i>' +
          '</summary>' +
          '<div class="pr-body">' +
          '<div class="pr-lines">' +
            '<div><span>Gaji pokok</span><b>' + formatRupiah(r.base_salary) + '</b></div>' +
            '<div><span>Komisi layanan <small>(' + commRule + ')</small></span><b>' + formatRupiah(r.commission) + '</b></div>' +
            (Number(r.product_commission) > 0 ? '<div><span>Komisi produk</span><b>' + formatRupiah(r.product_commission) + '</b></div>' : '') +
            (Number(r.salary_protection) > 0 ? payrollProtectionHtml(r) : '') +
            '<div><span>Bonus <small>(' + escapeHtml(bonusRule) + ')</small></span><b>' + formatRupiah(r.bonus) + '</b></div>' +
            (Number(r.allowance) > 0 ? '<div><span>Uang harian <small>(absensi)</small></span><b>' + formatRupiah(r.allowance) + '</b></div>' : '') +
            '<div class="pr-total"><span>Total hak</span><b>' + formatRupiah(total) + '</b></div>' +
            (Number(r.advance) > 0 ? '<div class="pr-adv"><span>Potongan bon <small>(' + payrollAdvanceNote(r) + ')</small></span><b>&minus;' + formatRupiah(r.advance) + '</b></div>' +
              '<div class="pr-total"><span>Gaji bersih</span><b>' + formatRupiah(r.net_total) + '</b></div>' : '') +
            (Number(r.advance_excess) > 0 ? '<div class="pr-over"><span>Bon melebihi gaji <small>(' + payrollExcessNote(r) + ')</small></span><b>' + formatRupiah(r.advance_excess) + '</b></div>' : '') +
            '<div><span>Sudah dibayar</span><b>' + formatRupiah(r.paid) + '</b></div>' +
            (Number(r.recorded_unpaid) > 0 ? '<div><span>Menunggu dibayar</span><b>' + formatRupiah(r.recorded_unpaid) + '</b></div>' : '') +
            (Number(r.paid_elsewhere) > 0 ? '<div><span>Sudah terbayar lebih di cabang lain</span><b>&minus;' + formatRupiah(r.paid_elsewhere) + '</b></div>' : '') +
            '<div class="pr-remain"><span>' + (Number(r.recorded_unpaid) > 0 ? 'Sisa yang belum dicatat' : 'Sisa') + '</span><b>' + formatRupiah(remain) + '</b></div>' +
            (Number(r.overpaid) > 0 ? '<div class="pr-over"><span>Kelebihan bayar</span><b>' + formatRupiah(r.overpaid) + '</b></div>' : '') +
          '</div>' +
          '<div class="pr-aside">' + payrollShiftHtml(r) + payrollSplitHtml(r) +
            '<div class="pr-actions">' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="openPayslip(\'' + key + '\')"><i data-lucide="file-text" style="width:14px;height:14px;"></i> Slip Gaji</button>' +
              (payFor(r.barber_id) && remain > 0 ? '<button type="button" class="btn btn-primary btn-sm" onclick="openPayoutModal(\'' + key + '\')"><i data-lucide="wallet" style="width:14px;height:14px;"></i> Catat Pembayaran</button>' : '') +
            '</div>' +
            (canPay && !payFor(r.barber_id) ? '<div class="pr-sub" style="margin-top:8px;">Gaji Anda sendiri dicatat oleh Owner.</div>' : '') +
          '</div></div></details>';
      };
      // Owner tanpa filter cabang: kelompokkan per cabang dengan subtotal
      var cards;
      if (grouped) {
        groupIds.sort(function(a, b) { return (a ? 0 : 1) - (b ? 0 : 1) || getBranchName(a).localeCompare(getBranchName(b)); });
        cards = groupIds.map(function(k) {
          var g = list.filter(function(r) { return (r.branch_id || '') === k; });
          var t = 0, pd = 0, rm = 0, wt = 0;
          g.forEach(function(r) { wt += Number(r.recorded_unpaid || 0); t += Number(r.net_total != null ? r.net_total : r.total); pd += Number(r.paid); rm += Number(r.remaining); });
          return '<div class="pr-group">' +
            '<div class="pr-group-head"><div class="nm"><i data-lucide="map-pin" style="width:16px;height:16px;"></i> ' + escapeHtml(k ? getBranchName(k) : 'Tanpa cabang') +
              ' <span>' + g.length + ' staf</span></div>' +
              '<div class="sum"><span>Total <b>' + formatRupiah(t) + '</b></span><span>Dibayar <b>' + formatRupiah(pd) + '</b></span>' + (wt > 0 ? '<span>Menunggu <b>' + formatRupiah(wt) + '</b></span>' : '') + '<span>Sisa <b' + (rm > 0 ? ' class="due"' : '') + '>' + formatRupiah(rm) + '</b></span></div>' +
            '</div>' +
            '<div class="pr-grid">' + g.map(cardHtml).join('') + '</div>' +
          '</div>';
        }).join('');
      } else {
        cards = list.map(cardHtml).join('');
        if (cards) cards = '<div class="pr-grid">' + cards + '</div>';
      }

      var payoutBranch = function(p) {
        if (p.branch_id) return p.branch_id;
        var bb = findBarberAny(p.barber_id);
        return (bb && bb.branch_id) || '';
      };
      var multiBranch = getActiveBranches().length > 1;
      var payouts = (APP_STATE.data.commissionPayouts || []).filter(function(p) {
        if (p.period_month !== month) return false;
        return list.some(function(r) { return r.barber_id === p.barber_id && (r.branch_id || '') === payoutBranch(p); });
      }).slice().sort(function(a, b) { return String(b.created_at || '').localeCompare(String(a.created_at || '')); });
      var payoutRows = payouts.map(function(p) {
        var parts = [];
        if (Number(p.base_salary) > 0) parts.push('Pokok ' + formatRupiah(p.base_salary));
        if (Number(p.total_commission) > 0) parts.push('Komisi ' + formatRupiah(p.total_commission));
        if (Number(p.bonus_amount) > 0) parts.push('Bonus ' + formatRupiah(p.bonus_amount));
        if (Number(p.allowance_amount) > 0) parts.push('Uang harian ' + formatRupiah(p.allowance_amount));
        return '<div class="trx-row">' +
          '<div class="trx-ic"><i data-lucide="banknote"></i></div>' +
          '<div class="trx-main"><div class="trx-top"><b>' + escapeHtml(getBarberName(p.barber_id)) + '</b>' +
            '<span class="badge ' + (p.status === 'paid' ? 'badge-green' : 'badge-amber') + '">' + (p.status === 'paid' ? 'Dibayar' : 'Menunggu dibayar') + '</span></div>' +
            '<div class="trx-sub">' + escapeHtml(parts.join(' · ') || '-') + (multiBranch ? ' · ' + escapeHtml(getBranchName(payoutBranch(p))) : '') + '</div>' +
            (p.notes ? '<div class="trx-items">' + escapeHtml(p.notes) + '</div>' : '') +
            '<div class="trx-when">' + escapeHtml(String(p.paid_at || p.created_at || '').slice(0, 16).replace('T', ' ')) + '</div></div>' +
          '<div class="trx-side"><div class="trx-total">' + formatRupiah(p.total_paid) + '</div><div class="trx-act">' +
            (p.status !== 'paid' && payFor(p.barber_id) ? '<button type="button" class="btn btn-soft btn-sm" style="width:auto;padding:0 12px;" onclick="markPayoutAsPaid(\'' + p.id + '\')">Tandai Dibayar</button>' : '') +
            (me.role === 'owner' ? '<button type="button" class="btn btn-danger btn-sm" title="Hapus catatan" aria-label="Hapus catatan pembayaran" onclick="deletePayout(\'' + p.id + '\')"><i data-lucide="trash-2" style="width:14px;height:14px;"></i></button>' : '') +
          '</div></div>' +
        '</div>';
      }).join('');

      var legacy = (APP_STATE.data.commissionPayouts || []).filter(function(p) { return !p.period_month; }).length;

      box.innerHTML =
        '<div class="kpi-grid trx-kpi pr-kpi' + (sumWait > 0 ? ' four' : '') + '">' +
          '<div class="card kpi-card dark"><div class="kpi-label">Total gaji ' + escapeHtml(payrollMonthLabel(month)) + '</div><div class="kpi-val">' + formatRupiah(sumTotal) + '</div></div>' +
          '<div class="card kpi-card"><div class="kpi-label">Sudah dibayar</div><div class="kpi-val">' + formatRupiah(sumPaid) + '</div></div>' +
          (sumWait > 0 ? '<div class="card kpi-card"><div class="kpi-label">Menunggu dibayar</div><div class="kpi-val">' + formatRupiah(sumWait) + '</div></div>' : '') +
          '<div class="card kpi-card"><div class="kpi-label">' + (sumWait > 0 ? 'Belum dicatat' : 'Sisa') + '</div><div class="kpi-val">' + formatRupiah(sumRemain) + '</div></div>' +
        '</div>' +
        (cards ? cards : '<div class="card" style="text-align:center;color:var(--text-muted);padding:28px;">Tidak ada data gaji untuk ditampilkan.</div>') +
        '<div class="card pr-hist" style="margin-top:16px;padding:14px 16px;">' +
          '<h3 style="font-size:1rem;font-weight:800;margin-bottom:6px;">Riwayat Pembayaran ' + escapeHtml(payrollMonthLabel(month)) + '</h3>' +
          (payoutRows || '<div style="text-align:center;color:var(--text-muted);padding:18px;">Belum ada pembayaran tercatat untuk bulan ini.</div>') +
          (legacy ? '<div style="font-size:0.74rem;color:var(--text-muted);margin-top:8px;">Ada ' + legacy + ' catatan pencairan lama (sebelum sistem bulanan) yang tidak terhubung ke bulan tertentu.</div>' : '') +
        '</div>';
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }

    function payrollAdvanceNote(r) {
      var n = [];
      if (Number(r.advance_count) > 0) n.push(r.advance_count + ' bon');
      if (Number(r.advance_carry) > 0) n.push('sisa bulan lalu ' + formatRupiah(r.advance_carry));
      if (Number(r.advance_shared) > 0) n.push('dari cabang lain ' + formatRupiah(r.advance_shared));
      return n.join(', ') || 'bon';
    }
    // bon bulan 2026-12 ke atas yang melebihi gaji otomatis pindah ke bulan berikutnya (sama dengan payroll_calc)
    function payrollExcessNote(r) { return String(r.month) >= '2026-12' ? 'dipotong bulan berikutnya' : 'belum terpotong'; }

    function payrollProtectionHtml(r) {
      var isOwner = (APP_STATE.currentUser || {}).role === 'owner';
      var on = !!r.protection_eligible;
      var label = 'Proteksi gaji <small>(min. komisi ' + formatRupiah(r.salary_protection) + ')</small>';
      var state = on
        ? '<span class="pr-prot on">Masuk penuh ✓</span>'
        : '<span class="pr-prot">' + (r.protection_confirmed ? 'Tidak berlaku' : 'Belum dicentang') + '</span>';
      var html = '<div class="pr-prot-row"><span>' + label + '<br>' + state + '</span><b>' + formatRupiah(r.protection) + '</b></div>';
      if (isOwner) {
        html += '<label class="pr-check"><input type="checkbox" ' + (on ? 'checked' : '') + ' onchange="togglePayrollProtection(\'' + r.barber_id + '\', this.checked)">' +
          '<span>Masuk kerja penuh bulan ini (min. 8 jam/hari sesuai jadwal, libur maks. 4x) &rarr; proteksi berlaku' + (Number(r.branch_count || 1) > 1 ? ' (untuk semua cabang)' : '') + '</span></label>';
      }
      return html;
    }

    function togglePayrollProtection(barberId, on) {
      var r = payrollBarberRows(barberId).reduce(function(a, x) {
        ['paid', 'recorded_unpaid', 'total', 'protection'].forEach(function(k) { a[k] += Number(x[k] || 0); });
        return a;
      }, { paid: 0, recorded_unpaid: 0, total: 0, protection: 0 });
      var go = function() {
        showLoading('Menyimpan...');
        google.script.run
          .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); APP_STATE.payrollCache = null; renderActivePage(); })
          .withFailureHandler(function(e) { handleServerError(e); renderActivePage(); })
          .setPayrollProtection(APP_STATE.authToken, { barber_id: barberId, period_month: APP_STATE.payrollMonth, eligible: !!on });
      };
      if (!on && Number(r.paid || 0) + Number(r.recorded_unpaid || 0) > Number(r.total || 0) - Number(r.protection || 0) && typeof Swal !== 'undefined' && Swal.fire) {
        Swal.fire({ title: 'Matikan proteksi?', text: 'Pembayaran yang sudah dicatat bulan ini lebih besar dari gaji tanpa proteksi, sehingga akan tercatat kelebihan bayar.', icon: 'warning', showCancelButton: true, confirmButtonText: 'Ya, matikan', cancelButtonText: 'Batal' })
          .then(function(x) { if (x && x.isConfirmed) go(); else renderActivePage(); });
        return;
      }
      go();
    }

    // satu baris gaji = satu staf di satu cabang; kunci "barber_id|branch_id"
    function payrollKey(r) { return r.barber_id + '|' + (r.branch_id || ''); }
    function payrollRow(key) {
      var c = APP_STATE.payrollCache;
      if (!c) return null;
      var rows = c.rows || [];
      return String(key).indexOf('|') !== -1
        ? rows.find(function(r) { return payrollKey(r) === key; })
        : rows.find(function(r) { return r.barber_id === key; });
    }
    function payrollBarberRows(barberId) {
      var c = APP_STATE.payrollCache;
      return c ? (c.rows || []).filter(function(r) { return r.barber_id === barberId; }) : [];
    }
    function payrollSplitHtml(r) {
      if (Number(r.branch_count || 1) <= 1) return '';
      var parts = ['Bertugas di ' + r.branch_count + ' cabang bulan ini; gaji dihitung terpisah per cabang.'];
      if (Number(r.base_salary_full) > 0) parts.push('Gaji pokok: ' + Number(r.shift_days || 0) + ' dari ' + Number(r.shift_days_all || 0) + ' hari shift (penuh ' + formatRupiah(r.base_salary_full) + ').');
      if (Number(r.protection_full) > 0 || Number(r.bonus_full) > 0) {
        parts.push('Proteksi & bonus: porsi omzet cabang ini ' + formatRupiah(r.service_revenue) + ' dari ' + formatRupiah(r.service_revenue_all) + '.');
      }
      return '<div class="pr-split"><i data-lucide="git-branch" style="width:14px;height:14px;flex-shrink:0;margin-top:1px;"></i><span>' + escapeHtml(parts.join(' ')) + '</span></div>';
    }

    function openPayoutModal(key) {
      var r = payrollRow(key);
      if (!r) { showToast('warning', 'Data gaji belum dimuat. Coba lagi.'); return; }
      var remain = Number(r.remaining);
      var base = Math.min(Number(r.remaining_base), remain);
      var comm = Math.min(Number(r.remaining_commission), remain - base);
      var bonus = Math.min(Number(r.remaining_bonus), remain - base - comm);
      var allow = Math.max(0, Math.min(Number(r.remaining_allowance || 0), remain - base - comm - bonus));
      var showAllow = Number(r.allowance || 0) > 0 || Number(r.remaining_allowance || 0) !== 0;
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">Catat Pembayaran Gaji</h3>' +
        '<div style="font-size:0.84rem;color:var(--text-muted);margin-bottom:14px;">' + escapeHtml(r.name) + (Number(r.branch_count || 1) > 1 ? ' &middot; ' + escapeHtml(getBranchName(r.branch_id)) : '') + ' &middot; ' + escapeHtml(payrollMonthLabel(r.month)) + ' &middot; sisa ' + formatRupiah(remain) + '</div>' +
        '<form onsubmit="submitPayoutForm(event, \'' + payrollKey(r) + '\', \'' + r.month + '\')">' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label" for="payBase">Gaji pokok (Rp)</label><input type="text" inputmode="numeric" autocomplete="off" id="payBase" class="form-control" value="' + moneyText(Math.max(base, 0)) + '" oninput="moneyInput(this);updatePayoutTotal()"></div>' +
            '<div class="form-group"><label class="form-label" for="payComm">' + (Number(r.product_commission) > 0 ? 'Komisi layanan + produk + proteksi (Rp)' : 'Komisi + proteksi (Rp)') + '</label><input type="text" inputmode="numeric" autocomplete="off" id="payComm" class="form-control" value="' + moneyText(Math.max(comm, 0)) + '" oninput="moneyInput(this);updatePayoutTotal()"></div>' +
          '</div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label" for="payBonus">Bonus (Rp)</label><input type="text" inputmode="numeric" autocomplete="off" id="payBonus" class="form-control" value="' + moneyText(Math.max(bonus, 0)) + '" oninput="moneyInput(this);updatePayoutTotal()"></div>' +
            (showAllow ? '<div class="form-group"><label class="form-label" for="payAllow">Uang harian (Rp)</label><input type="text" inputmode="numeric" autocomplete="off" id="payAllow" class="form-control" value="' + moneyText(allow) + '" oninput="moneyInput(this);updatePayoutTotal()"></div>' : '') +
          (showAllow ? '</div><div class="grid-2">' : '') +
            '<div class="form-group"><label class="form-label" for="payStatus">Status</label><select id="payStatus" class="form-control"><option value="paid">Sudah dibayar</option><option value="unpaid">Menunggu dibayar</option></select></div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label" for="payNotes">Catatan (opsional)</label><input type="text" id="payNotes" class="form-control" maxlength="200" placeholder="Contoh: transfer BCA, kasbon dipotong, dll."></div>' +
          '<div class="reward-strip" style="margin-bottom:14px;padding:12px 14px;"><div class="tx"><b>Total dicatat</b><span id="payTotalHint">maks. ' + formatRupiah(remain) + '</span></div><b id="payTotal" style="font-size:1.1rem;color:var(--primary);">' + formatRupiah(base + comm + bonus + allow) + '</b></div>' +
          '<input type="hidden" id="payMax" value="' + remain + '">' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function updatePayoutTotal() {
      var v = moneyVal;
      var t = v('payBase') + v('payComm') + v('payBonus') + v('payAllow');
      var max = Number(document.getElementById('payMax').value || 0);
      var el = document.getElementById('payTotal');
      if (el) { el.textContent = formatRupiah(t); el.style.color = t > max ? 'var(--danger)' : 'var(--primary)'; }
      var h = document.getElementById('payTotalHint');
      if (h) h.textContent = t > max ? 'Melebihi sisa ' + formatRupiah(max) : 'maks. ' + formatRupiah(max);
    }

    function submitPayoutForm(event, key, month) {
      event.preventDefault();
      var r = payrollRow(key) || {};
      var payload = {
        barber_id: r.barber_id || String(key).split('|')[0],
        period_month: month,
        branch_id: r.branch_id || '',
        base_salary: moneyVal('payBase'),
        total_commission: moneyVal('payComm'),
        bonus_amount: moneyVal('payBonus'),
        allowance_amount: moneyVal('payAllow'),
        status: document.getElementById('payStatus').value,
        notes: document.getElementById('payNotes').value
      };
      var total = payload.base_salary + payload.total_commission + payload.bonus_amount + payload.allowance_amount;
      if (total <= 0) { showToast('warning', 'Total pembayaran harus lebih dari 0.'); return; }
      if (total > Number(r.remaining || 0) + 0.5) { showToast('warning', 'Total melebihi sisa gaji ' + formatRupiah(r.remaining) + '.'); return; }
      // jendela baru ditutup setelah berhasil, supaya isian tidak hilang bila gagal
      var btn = event.target.querySelector('button[type=submit]');
      if (btn.disabled) return;
      btn.disabled = true;
      showLoading('Menyimpan pembayaran gaji...');
      google.script.run
        .withSuccessHandler(function(res) { closeModal(); showToast('success', res.message); APP_STATE.payrollCache = null; refreshAllData(false); })
        .withFailureHandler(function(e) { btn.disabled = false; handleServerError(e); })
        .createCommissionPayout(APP_STATE.authToken, payload);
    }

    function deletePayout(id) {
      var go = function() {
        showLoading('Menghapus catatan...');
        google.script.run
          .withSuccessHandler(function(res) { showToast('success', res.message); APP_STATE.payrollCache = null; refreshAllData(false); })
          .withFailureHandler(handleServerError)
          .deleteCommissionPayout(APP_STATE.authToken, id);
      };
      if (typeof Swal !== 'undefined' && Swal.fire) {
        Swal.fire({ title: 'Hapus catatan pembayaran?', text: 'Sisa gaji bulan ini akan bertambah kembali sebesar nominal catatan ini.', icon: 'warning', showCancelButton: true, confirmButtonText: 'Ya, hapus', cancelButtonText: 'Batal' })
          .then(function(x) { if (x && x.isConfirmed) go(); });
      } else if (confirm('Hapus catatan pembayaran ini?')) go();
    }

    function payslipText(r) {
      var shop = (APP_STATE.data.settings || {}).shop_name || 'BarberSync';
      var L = function(a, b) { return a + ': ' + formatRupiah(b); };
      var t = ['*SLIP GAJI - ' + shop + '*', 'Periode: ' + payrollMonthLabel(r.month), 'Nama: ' + r.name,
        'Cabang: ' + (r.branch_id ? getBranchName(r.branch_id) : 'Semua cabang') + (Number(r.branch_count || 1) > 1 ? ' (gaji cabang ini saja)' : ''), '',
        'Layanan: ' + r.service_count + ' (omzet ' + formatRupiah(r.service_revenue) + ')',
        L('Gaji pokok', r.base_salary), L('Komisi layanan', r.commission)];
      if (Number(r.product_commission) > 0) t.push(L('Komisi produk', r.product_commission));
      if (Number(r.protection) > 0) t.push(L('Tambahan proteksi gaji', r.protection));
      t.push(L('Bonus', r.bonus));
      if (Number(r.allowance) > 0) t.push(L('Uang harian (absensi)', r.allowance));
      t.push('------------------', L('*Total hak*', r.total));
      if (Number(r.advance) > 0) t.push('Potongan bon (' + payrollAdvanceNote(r) + '): -' + formatRupiah(r.advance), L('*Gaji bersih*', r.net_total));
      t.push(L('Sudah dibayar', r.paid));
      if (Number(r.recorded_unpaid) > 0) t.push(L('Menunggu dibayar', r.recorded_unpaid));
      t.push(L('*Sisa*', r.remaining));
      if (Number(r.advance_excess) > 0) t.push('Bon melebihi gaji (' + payrollExcessNote(r) + '): ' + formatRupiah(r.advance_excess));
      if (Number(r.overpaid) > 0) t.push(L('Kelebihan bayar', r.overpaid));
      if (Number(r.salary_protection) > 0) t.push('Proteksi gaji: ' + (r.protection_eligible ? 'berlaku' : 'tidak berlaku bulan ini'));
      if (Number(r.branch_count || 1) > 1) t.push('Gaji pokok ' + Number(r.shift_days || 0) + ' dari ' + Number(r.shift_days_all || 0) + ' hari shift; proteksi & bonus sesuai porsi omzet cabang ini.');
      return t.join('\n');
    }

    function openPayslip(key) {
      var r = payrollRow(key);
      if (!r) { showToast('warning', 'Data gaji belum dimuat. Coba lagi.'); return; }
      var shop = (APP_STATE.data.settings || {}).shop_name || 'BarberSync';
      var line = function(a, b, strong) { return '<div class="pr-line' + (strong ? ' strong' : '') + '"><span>' + a + '</span><b>' + formatRupiah(b) + '</b></div>'; };
      var html =
        '<div id="payslipBox">' +
          '<div style="text-align:center;margin-bottom:12px;"><div style="font-weight:800;font-size:1.05rem;">' + escapeHtml(shop) + '</div>' +
          '<div style="font-size:0.8rem;color:var(--text-muted);">Slip Gaji &middot; ' + escapeHtml(payrollMonthLabel(r.month)) + '</div></div>' +
          '<div class="pr-line"><span>Nama</span><b>' + escapeHtml(r.name) + '</b></div>' +
          '<div class="pr-line"><span>Cabang</span><b>' + escapeHtml(r.branch_id ? getBranchName(r.branch_id) : 'Semua cabang') + '</b></div>' +
          '<div class="pr-line"><span>Layanan dikerjakan</span><b>' + r.service_count + ' (omzet ' + formatRupiah(r.service_revenue) + ')</b></div>' +
          '<hr style="border:none;border-top:1px dashed var(--border);margin:8px 0;">' +
          line('Gaji pokok', r.base_salary) + line('Komisi layanan', r.commission) +
          (Number(r.product_commission) > 0 ? line('Komisi produk', r.product_commission) : '') +
          (Number(r.protection) > 0 ? line('Tambahan proteksi gaji', r.protection) : '') +
          line('Bonus', r.bonus) +
          (Number(r.allowance) > 0 ? line('Uang harian (absensi)', r.allowance) : '') +
          '<hr style="border:none;border-top:1px dashed var(--border);margin:8px 0;">' +
          line('Total hak', r.total, true) +
          (Number(r.advance) > 0 ? '<div class="pr-line"><span>Potongan bon (' + payrollAdvanceNote(r) + ')</span><b>&minus;' + formatRupiah(r.advance) + '</b></div>' + line('Gaji bersih', r.net_total, true) : '') +
          line('Sudah dibayar', r.paid) +
          (Number(r.recorded_unpaid) > 0 ? line('Menunggu dibayar', r.recorded_unpaid) : '') +
          line('Sisa', r.remaining, true) +
          (Number(r.advance_excess) > 0 ? line('Bon melebihi gaji (' + payrollExcessNote(r) + ')', r.advance_excess) : '') +
          (Number(r.overpaid) > 0 ? line('Kelebihan bayar', r.overpaid, true) : '') +
          (Number(r.salary_protection) > 0 ? '<div style="font-size:0.74rem;color:var(--text-muted);margin-top:8px;">Proteksi gaji ' + formatRupiah(r.salary_protection) + ': ' + (r.protection_eligible ? 'berlaku (masuk kerja penuh)' : 'tidak berlaku bulan ini') + '</div>' : '') +
          (Number(r.branch_count || 1) > 1 ? '<div style="font-size:0.74rem;color:var(--text-muted);margin-top:4px;">Slip ini hanya untuk cabang ' + escapeHtml(getBranchName(r.branch_id)) + '. Gaji pokok ' + Number(r.shift_days || 0) + ' dari ' + Number(r.shift_days_all || 0) + ' hari shift (penuh ' + formatRupiah(r.base_salary_full) + '); proteksi & bonus sesuai porsi omzet cabang ini.</div>' : '') +
        '</div>' +
        '<div style="display:flex;gap:8px;justify-content:flex-end;margin-top:16px;flex-wrap:wrap;">' +
          '<button type="button" class="btn btn-secondary" onclick="closeModal()">Tutup</button>' +
          '<a class="btn btn-soft" target="_blank" rel="noopener" href="https://wa.me/?text=' + encodeURIComponent(payslipText(r)) + '">Kirim WhatsApp</a>' +
          '<button type="button" class="btn btn-primary" onclick="printPayslip()">Cetak</button>' +
        '</div>';
      openModal(html);
    }

    function printPayslip() {
      var box = document.getElementById('payslipBox');
      if (!box) return;
      var w = window.open('', '_blank');
      if (!w) { showToast('warning', 'Pop-up diblokir browser. Izinkan pop-up untuk mencetak.'); return; }
      w.document.write('<!doctype html><html><head><meta charset="utf-8"><title>Slip Gaji</title><style>' +
        'body{font-family:Arial,sans-serif;max-width:420px;margin:24px auto;color:#111;font-size:14px}' +
        '.pr-line{display:flex;justify-content:space-between;gap:12px;padding:5px 0}.pr-line.strong{font-weight:700;font-size:15px}' +
        'hr{border:none;border-top:1px dashed #999}</style></head><body>' + box.innerHTML +
        '<script>window.onload=function(){window.print();}<\/script></body></html>');
      w.document.close();
    }

    function markPayoutAsPaid(id) {
      showLoading('Memperbarui status...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); APP_STATE.payrollCache = null; refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .markPayoutPaid(APP_STATE.authToken, id);
    }

    /* =========================================================================
       10. MODUL PENGELUARAN (EXPENSES - KHUSUS OWNER)
       ========================================================================= */
    /* =========================================================================
       BON (KASBON) KARYAWAN
       ========================================================================= */
    function advanceCanManage() {
      var r = (APP_STATE.currentUser || {}).role;
      return r === 'owner' || (r === 'manager' && hasModule('advances'));
    }
    function loadAdvances(cb) {
      google.script.run
        .withSuccessHandler(function(rows) { APP_STATE.advances = rows || []; APP_STATE.advLoadedAt = Date.now(); paintAdvanceBadge(); if (cb) cb(); })
        .withFailureHandler(function(err) {
          var box = document.getElementById('advBody');
          if (box) box.innerHTML = '<div class="card" style="color:var(--danger);">Gagal memuat data bon: ' + escapeHtml((err && err.message) || String(err)) + '</div>';
        })
        .listEmployeeAdvances(APP_STATE.authToken);
    }
    function reloadAdvances() {
      APP_STATE.payrollCache = null;
      loadAdvances(function() { if (APP_STATE.activePage === 'advances') drawAdvances(); });
    }
    // pengajuan yang bisa diproses akun ini (manajer tidak memproses pengajuannya sendiri)
    function advanceCanReview(a) {
      if (!advanceCanManage() || a.status !== 'pending') return false;
      var me = getMyStaffRow();
      return (APP_STATE.currentUser || {}).role === 'owner' || !me || me.id !== a.barber_id;
    }
    function paintAdvanceBadge() {
      var el = document.querySelector('[data-badge="advances"]');
      if (!el) return;
      var n = (APP_STATE.advances || []).filter(advanceCanReview).length;
      el.textContent = n ? String(n) : '';
      el.title = n ? n + ' pengajuan bon menunggu persetujuan' : '';
    }
    function maybeRefreshAdvances() {
      if (!advanceCanManage() || !APP_STATE.authToken) return;
      if (APP_STATE.advLoading || (APP_STATE.advLoadedAt && Date.now() - APP_STATE.advLoadedAt < 60000)) return;
      APP_STATE.advLoading = true;
      loadAdvances(function() { APP_STATE.advLoading = false; });
      setTimeout(function() { APP_STATE.advLoading = false; }, 15000);
    }
    function renderAdvancesPage() {
      var canManage = advanceCanManage();
      var mine = getMyStaffRow();
      document.getElementById('mainContent').innerHTML =
        '<div class="card" style="margin-bottom:16px;">' +
          '<div class="bk-head" style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;">' +
            '<div><h3 style="font-size:1.05rem;font-weight:800;">' + (canManage ? 'Bon Karyawan' : 'Bon Saya') + '</h3>' +
            '<div style="font-size:0.8rem;color:var(--text-muted);margin-top:2px;">' +
              (canManage
                ? 'Karyawan mengajukan bon, lalu Owner/Manajer menyetujui atau menolak. Bon yang disetujui otomatis memotong gaji pada bulan potong yang dipilih (lihat Gaji &amp; Komisi). Bon yang dikembalikan tunai ditandai <b>Lunas</b>.'
                : 'Ajukan bon (kasbon) ke Owner/Manajer. Setelah disetujui, bon akan memotong gaji Anda pada bulan potong yang dipilih.') +
            '</div></div>' +
            '<div style="display:flex;gap:8px;flex-wrap:wrap;">' +
              (mine ? '<button type="button" class="btn ' + (canManage ? 'btn-secondary' : 'btn-primary') + ' btn-sm" onclick="openAdvanceRequestModal()"><i data-lucide="send" style="width:15px;height:15px;"></i> Ajukan Bon</button>' : '') +
              (canManage ? '<button type="button" class="btn btn-primary btn-sm" onclick="openAdvanceModal()"><i data-lucide="plus" style="width:15px;height:15px;"></i> Catat Bon</button>' : '') +
            '</div>' +
          '</div>' +
        '</div>' +
        '<div id="advBody"><div class="card" style="text-align:center;color:var(--text-muted);padding:32px;">Memuat data bon...</div></div>';
      if (typeof lucide !== 'undefined') lucide.createIcons();
      if (APP_STATE.advances) drawAdvances();
      loadAdvances(function() { if (APP_STATE.activePage === 'advances') drawAdvances(); });
    }
    function setAdvanceFilter(f) { APP_STATE.advanceFilter = f; drawAdvances(); }
    var ADV_STATUS = {
      pending: ['badge-amber', 'Menunggu persetujuan'], active: ['badge-blue', 'Aktif'], repaid: ['badge-green', 'Lunas tunai'],
      rejected: ['badge-red', 'Ditolak'], cancelled: ['badge-gray', 'Dibatalkan']
    };
    function advanceRowHtml(a, canManage) {
      var me = APP_STATE.currentUser || {};
      var mine = getMyStaffRow();
      var st = ADV_STATUS[a.status] || ['badge-gray', a.status];
      var closed = a.status === 'rejected' || a.status === 'cancelled';
      var acts = '';
      if (advanceCanReview(a)) {
        acts += '<button type="button" class="btn btn-primary btn-sm" style="width:auto;padding:0 10px;" onclick="openAdvanceReviewModal(\'' + a.id + '\')">Setujui</button>' +
                '<button type="button" class="btn btn-secondary btn-sm" style="width:auto;padding:0 10px;" onclick="rejectAdvance(\'' + a.id + '\')">Tolak</button>';
      } else if (a.status === 'pending' && mine && mine.id === a.barber_id) {
        acts += '<button type="button" class="btn btn-secondary btn-sm" style="width:auto;padding:0 10px;" onclick="cancelAdvanceRequest(\'' + a.id + '\')">Batalkan</button>';
      }
      if (canManage && a.status === 'active') {
        acts += '<button type="button" class="btn btn-soft btn-sm" style="width:auto;padding:0 10px;" title="Dikembalikan tunai, tidak memotong gaji" onclick="toggleAdvanceRepaid(\'' + a.id + '\', true)">Lunas</button>' +
                '<button type="button" class="btn btn-secondary btn-sm" title="Ubah" onclick="openAdvanceModal(\'' + a.id + '\')"><i data-lucide="pencil" style="width:14px;height:14px;"></i></button>';
      }
      if (canManage && a.status === 'repaid') {
        acts += '<button type="button" class="btn btn-secondary btn-sm" style="width:auto;padding:0 10px;" onclick="toggleAdvanceRepaid(\'' + a.id + '\', false)">Aktifkan</button>';
      }
      if (me.role === 'owner' && a.status !== 'pending') acts += '<button type="button" class="btn btn-danger btn-sm" title="Hapus" onclick="deleteAdvance(\'' + a.id + '\')"><i data-lucide="trash-2" style="width:14px;height:14px;"></i></button>';

      var when = a.status === 'repaid' ? 'Dikembalikan ' + escapeHtml(String(a.repaid_at || '').slice(0, 10))
        : closed ? (a.status === 'rejected' ? 'Ditolak ' : 'Dibatalkan ') + escapeHtml(String(a.reviewed_at || '').slice(0, 10))
        : 'Potong gaji ' + escapeHtml(payrollMonthLabel(a.deduct_month));
      var review = '';
      if (a.status === 'pending' && !advanceCanReview(a) && canManage && mine && mine.id === a.barber_id && me.role !== 'owner') review = '<div class="adv-review">Pengajuan Anda sendiri disetujui oleh Owner.</div>';
      if (a.status === 'rejected' && a.review_note) review = '<div class="adv-review">Alasan ditolak: <b>' + escapeHtml(a.review_note) + '</b></div>';
      else if (a.review_note && a.status !== 'cancelled') review = '<div class="adv-review">Catatan persetujuan: <b>' + escapeHtml(a.review_note) + '</b></div>';
      if (a.requested_amount != null && Number(a.requested_amount) !== Number(a.amount)) review += '<div class="adv-review">Diajukan ' + formatRupiah(a.requested_amount) + ', disetujui ' + formatRupiah(a.amount) + '</div>';

      return '<div class="trx-row adv-row ' + (closed ? 'closed' : a.status) + '">' +
        '<div class="trx-ic"><i data-lucide="' + (a.status === 'repaid' ? 'check' : a.status === 'pending' ? 'hourglass' : closed ? 'x' : 'hand-coins') + '"></i></div>' +
        '<div class="trx-main"><div class="trx-top"><b>' + escapeHtml(a.barber_name || getBarberName(a.barber_id)) + '</b>' +
          '<span class="badge ' + st[0] + '">' + st[1] + '</span></div>' +
          '<div class="trx-sub"><span class="adv-month"><i data-lucide="calendar" style="width:12px;height:12px;"></i>' + when + '</span></div>' +
          (a.notes ? '<div class="trx-items">' + escapeHtml(a.notes) + '</div>' : '') +
          review +
          '<div class="trx-when">' + (a.source === 'request' ? 'Diajukan ' : 'Bon tanggal ') + escapeHtml(a.source === 'request' ? String(a.created_at || a.advance_date).slice(0, 16).replace('T', ' ') : a.advance_date) +
            (getActiveBranches().length > 1 && a.branch_id ? ' &middot; ' + escapeHtml(getBranchName(a.branch_id)) : '') + '</div></div>' +
        '<div class="trx-side"><div class="trx-total">' + formatRupiah(a.amount) + '</div>' + (acts ? '<div class="trx-act">' + acts + '</div>' : '') + '</div>' +
      '</div>';
    }
    function drawAdvances() {
      var box = document.getElementById('advBody');
      if (!box) return;
      var canManage = advanceCanManage();
      var f = homeBranchFilter();
      var myRow = getMyStaffRow();
      var all = (APP_STATE.advances || []).filter(function(a) {
        if (myRow && a.barber_id === myRow.id) return true; // bon milik sendiri selalu tampil, apa pun cabang tugas hari itu
        if (!f) return true;
        var b = findBarberAny(a.barber_id);
        return (a.branch_id || (b && b.branch_id) || '') === f || !(a.branch_id || (b && b.branch_id));
      });
      var cur = (APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10)).slice(0, 7);
      var by = function(st) { return all.filter(function(a) { return a.status === st; }); };
      var pending = by('pending'), active = by('active'), repaid = by('repaid');
      var closed = all.filter(function(a) { return a.status === 'rejected' || a.status === 'cancelled'; });
      var sum = function(arr) { return arr.reduce(function(t, a) { return t + Number(a.amount || 0); }, 0); };
      var thisMonth = active.filter(function(a) { return a.deduct_month === cur; });
      var filter = APP_STATE.advanceFilter || (pending.length ? 'pending' : 'active');
      var list = filter === 'all' ? all : filter === 'closed' ? closed : by(filter);

      var per = {};
      active.forEach(function(a) {
        var k = a.barber_id;
        if (!per[k]) per[k] = { name: a.barber_name || getBarberName(k), total: 0, n: 0 };
        per[k].total += Number(a.amount || 0); per[k].n++;
      });
      var perHtml = Object.keys(per).sort(function(x, y) { return per[y].total - per[x].total; }).map(function(k) {
        var p = per[k];
        return '<div class="pr-line"><span>' + escapeHtml(p.name) + ' <small style="color:var(--text-muted);">(' + p.n + ' bon)</small></span><b>' + formatRupiah(p.total) + '</b></div>';
      }).join('');

      var tab = function(id, label, n) {
        return '<button type="button" class="bk-tab' + (filter === id ? ' active' : '') + '" onclick="setAdvanceFilter(\'' + id + '\')">' + label + ' <span>' + n + '</span></button>';
      };
      var toReview = pending.filter(advanceCanReview);
      var rows = list.map(function(a) { return advanceRowHtml(a, canManage); }).join('');
      var empty = { pending: 'Tidak ada pengajuan yang menunggu.', active: 'Tidak ada bon aktif.', repaid: 'Belum ada bon yang lunas tunai.', closed: 'Tidak ada pengajuan yang ditolak/dibatalkan.', all: 'Belum ada catatan bon.' }[filter];

      box.innerHTML =
        '<div class="kpi-grid trx-kpi">' +
          '<div class="card kpi-card dark"><div class="kpi-label">' + (canManage ? 'Total bon aktif' : 'Bon aktif saya') + '</div><div class="kpi-val">' + formatRupiah(sum(active)) + '</div></div>' +
          '<div class="card kpi-card"><div class="kpi-label">Dipotong gaji ' + escapeHtml(payrollMonthLabel(cur)) + '</div><div class="kpi-val">' + formatRupiah(sum(thisMonth)) + '</div></div>' +
          '<div class="card kpi-card"><div class="kpi-label">Menunggu persetujuan</div><div class="kpi-val">' + pending.length + ' <small style="font-size:0.75rem;font-weight:600;color:var(--text-muted);">(' + formatRupiah(sum(pending)) + ')</small></div></div>' +
        '</div>' +
        (toReview.length && filter !== 'pending' ? '<div class="card adv-pending-card" style="margin-bottom:16px;padding:14px 16px;display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap;">' +
          '<div><b>' + toReview.length + ' pengajuan bon</b> menunggu persetujuan Anda.</div>' +
          '<button type="button" class="btn btn-primary btn-sm" style="width:auto;" onclick="setAdvanceFilter(\'pending\')">Lihat pengajuan</button></div>' : '') +
        (canManage && perHtml ? '<div class="card" style="margin-bottom:16px;padding:14px 16px;"><h3 style="font-size:0.95rem;font-weight:800;margin-bottom:6px;">Bon aktif per karyawan</h3>' + perHtml + '</div>' : '') +
        '<div class="card" style="padding:14px 16px;">' +
          '<div class="adv-filter"><div class="bk-tabs">' +
            tab('pending', 'Menunggu', pending.length) + tab('active', 'Aktif', active.length) + tab('repaid', 'Lunas', repaid.length) +
            tab('closed', 'Ditolak/Batal', closed.length) + tab('all', 'Semua', all.length) +
          '</div></div>' +
          (rows || '<div style="text-align:center;color:var(--text-muted);padding:24px;">' + empty + '</div>') +
        '</div>';
      if (typeof lucide !== 'undefined') lucide.createIcons();
    }
    function advMonthOptions(selected, from) {
      var p = from.split('-'), y = Number(p[0]), m = Number(p[1]), out = '';
      for (var i = 0; i < 4; i++) {
        var v = y + '-' + (m < 10 ? '0' : '') + m;
        out += '<option value="' + v + '"' + (v === selected ? ' selected' : '') + '>' + payrollMonthLabel(v) + '</option>';
        m++; if (m > 12) { m = 1; y++; }
      }
      return out;
    }
    function openAdvanceRequestModal() {
      var mine = getMyStaffRow();
      if (!mine) { showToast('warning', 'Akun Anda belum terhubung ke data karyawan.'); return; }
      var cur = (APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10)).slice(0, 7);
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">Ajukan Bon</h3>' +
        '<div style="font-size:0.82rem;color:var(--text-muted);margin-bottom:14px;">' + escapeHtml(mine.name) + ' &middot; pengajuan akan diperiksa Owner/Manajer. Jika disetujui, bon memotong gaji pada bulan yang dipilih.</div>' +
        '<form onsubmit="submitAdvanceRequest(event)">' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Nominal (Rp)</label><input type="number" min="1" step="1" id="arAmt" class="form-control" required></div>' +
            '<div class="form-group"><label class="form-label">Potong dari gaji</label><select id="arMonth" class="form-control">' + advMonthOptions(cur, cur) + '</select></div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">Alasan / keperluan</label><input type="text" id="arNotes" class="form-control" maxlength="200" required placeholder="Contoh: biaya sekolah anak"></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Kirim Pengajuan</button>' +
          '</div>' +
        '</form>');
    }
    function submitAdvanceRequest(event) {
      event.preventDefault();
      var payload = {
        amount: Number(document.getElementById('arAmt').value || 0),
        deduct_month: document.getElementById('arMonth').value,
        notes: document.getElementById('arNotes').value.trim()
      };
      if (!(payload.amount > 0)) { showToast('warning', 'Nominal bon harus lebih dari 0.'); return; }
      if (!payload.notes) { showToast('warning', 'Alasan pengajuan wajib diisi.'); return; }
      closeModal();
      showLoading('Mengirim pengajuan...');
      google.script.run
        .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); APP_STATE.advanceFilter = 'pending'; reloadAdvances(); })
        .withFailureHandler(handleServerError)
        .requestEmployeeAdvance(APP_STATE.authToken, payload);
    }
    function cancelAdvanceRequest(id) {
      var go = function() {
        showLoading('Membatalkan...');
        google.script.run
          .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); reloadAdvances(); })
          .withFailureHandler(handleServerError)
          .cancelEmployeeAdvanceRequest(APP_STATE.authToken, id);
      };
      if (typeof Swal !== 'undefined' && Swal.fire) {
        Swal.fire({ title: 'Batalkan pengajuan bon?', icon: 'question', showCancelButton: true, confirmButtonText: 'Ya, batalkan', cancelButtonText: 'Tidak' })
          .then(function(x) { if (x && x.isConfirmed) go(); });
      } else if (confirm('Batalkan pengajuan bon ini?')) go();
    }
    function openAdvanceReviewModal(id) {
      var a = (APP_STATE.advances || []).find(function(x) { return x.id === id; });
      if (!a) return;
      openModal(
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">Setujui Pengajuan Bon</h3>' +
        '<div style="font-size:0.82rem;color:var(--text-muted);margin-bottom:10px;">' + escapeHtml(a.barber_name || getBarberName(a.barber_id)) + ' mengajukan ' + formatRupiah(a.amount) + '.</div>' +
        (a.notes ? '<div class="reward-strip" style="margin-bottom:14px;padding:10px 14px;"><div class="tx"><b>Alasan</b><span>' + escapeHtml(a.notes) + '</span></div></div>' : '') +
        '<form onsubmit="submitAdvanceReview(event, \'' + a.id + '\')">' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Nominal disetujui (Rp)</label><input type="number" min="1" step="1" id="avAmt" class="form-control" value="' + Number(a.amount) + '" required></div>' +
            '<div class="form-group"><label class="form-label">Potong dari gaji</label><select id="avMonth" class="form-control">' + advMonthOptions(a.deduct_month, String(a.advance_date).slice(0, 7)) + '</select></div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">Catatan (opsional)</label><input type="text" id="avNote" class="form-control" maxlength="200" placeholder="Contoh: diambil dari laci kasir"></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Setujui Bon</button>' +
          '</div>' +
        '</form>');
    }
    function submitAdvanceReview(event, id) {
      event.preventDefault();
      var payload = { id: id, approve: true, amount: Number(document.getElementById('avAmt').value || 0),
                      deduct_month: document.getElementById('avMonth').value, note: document.getElementById('avNote').value.trim() };
      if (!(payload.amount > 0)) { showToast('warning', 'Nominal bon harus lebih dari 0.'); return; }
      closeModal();
      showLoading('Menyetujui bon...');
      google.script.run
        .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); reloadAdvances(); })
        .withFailureHandler(handleServerError)
        .reviewEmployeeAdvance(APP_STATE.authToken, payload);
    }
    function rejectAdvance(id) {
      var go = function(reason) {
        showLoading('Menolak pengajuan...');
        google.script.run
          .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); reloadAdvances(); })
          .withFailureHandler(handleServerError)
          .reviewEmployeeAdvance(APP_STATE.authToken, { id: id, approve: false, note: reason });
      };
      if (typeof Swal !== 'undefined' && Swal.fire) {
        Swal.fire({ title: 'Tolak pengajuan bon?', input: 'text', inputLabel: 'Alasan penolakan (akan dilihat karyawan)', inputAttributes: { maxlength: 200 },
                    showCancelButton: true, confirmButtonText: 'Tolak', cancelButtonText: 'Batal', confirmButtonColor: '#C2412F',
                    inputValidator: function(v) { return (v || '').trim() ? undefined : 'Alasan wajib diisi'; } })
          .then(function(x) { if (x && x.isConfirmed) go(String(x.value).trim()); });
      } else {
        var r = prompt('Alasan penolakan:');
        if (r && r.trim()) go(r.trim());
      }
    }
    function openAdvanceModal(id) {
      var a = id ? (APP_STATE.advances || []).find(function(x) { return x.id === id; }) : null;
      var today = APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10);
      var mine = getHomeBranchId();
      var f = homeBranchFilter();
      var staff = (APP_STATE.data.barbers || []).filter(function(b) {
        if (a && b.id === a.barber_id) return true;
        if (b.status === 'off') return false;
        if (mine) return b.branch_id === mine;
        return !f || !b.branch_id || b.branch_id === f;
      }).sort(function(x, y) { return String(x.name).localeCompare(String(y.name)); });
      var opts = '<option value="">-- Pilih karyawan --</option>' + staff.map(function(b) {
        return '<option value="' + b.id + '"' + (a && a.barber_id === b.id ? ' selected' : '') + '>' + escapeHtml(b.name) +
          (getActiveBranches().length > 1 && b.branch_id ? ' (' + escapeHtml(getBranchName(b.branch_id)) + ')' : '') + '</option>';
      }).join('');
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:4px;">' + (a ? 'Ubah Bon' : 'Catat Bon Karyawan') + '</h3>' +
        '<div style="font-size:0.82rem;color:var(--text-muted);margin-bottom:14px;">Nominal bon akan memotong gaji karyawan pada bulan potong yang dipilih.</div>' +
        '<form onsubmit="submitAdvanceForm(event, \'' + (a ? a.id : '') + '\')">' +
          '<div class="form-group"><label class="form-label">Karyawan</label><select id="advStaff" class="form-control" required onchange="syncAdvanceBranch()">' + opts + '</select></div>' +
          advanceBranchFieldHtml(a, mine) +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Nominal (Rp)</label><input type="number" min="1" step="1" id="advAmt" class="form-control" value="' + (a ? Number(a.amount) : '') + '" required></div>' +
            '<div class="form-group"><label class="form-label">Tanggal bon</label><input type="date" id="advDate" class="form-control" max="' + today + '" value="' + (a ? a.advance_date : today) + '" onchange="syncAdvanceMonth()" required></div>' +
          '</div>' +
          '<div class="form-group"><label class="form-label">Potong dari gaji bulan</label><input type="month" id="advMonth" class="form-control" min="' + (a ? a.advance_date : today).slice(0, 7) + '" value="' + (a ? a.deduct_month : today.slice(0, 7)) + '" required>' +
            '<div style="font-size:0.74rem;color:var(--text-muted);margin-top:4px;">Pilih bulan berikutnya jika gaji bulan ini sudah dibayarkan atau bon ingin dicicil.</div></div>' +
          '<div class="form-group"><label class="form-label">Keterangan (opsional)</label><input type="text" id="advNotes" class="form-control" maxlength="200" value="' + escapeHtml(a ? a.notes : '') + '" placeholder="Contoh: keperluan keluarga, diambil dari laci kasir"></div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Bon</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }
    /* Pilihan cabang bon: bon dipotong dari gaji di cabang ini. Owner bebas memilih; manager terkunci di cabangnya. */
    function advanceBranchFieldHtml(a, mine) {
      var brs = getActiveBranches();
      if (brs.length < 2) return '';
      var me = APP_STATE.currentUser || {};
      var locked = me.role !== 'owner' && !!mine;
      var staff = a ? (APP_STATE.data.barbers || []).find(function(b) { return b.id === a.barber_id; }) : null;
      var cur = locked ? mine : ((a && a.branch_id) || (staff && staff.branch_id) || '');
      if (a && a.branch_id && !brs.some(function(b) { return b.id === a.branch_id; })) brs = brs.concat([{ id: a.branch_id, name: getBranchName(a.branch_id) }]);
      var opts = (cur ? '' : '<option value="">-- Pilih cabang --</option>') + brs.map(function(b) {
        return '<option value="' + b.id + '"' + (b.id === cur ? ' selected' : '') + '>' + escapeHtml(b.name) + '</option>';
      }).join('');
      return '<div class="form-group"><label class="form-label">Cabang bon</label>' +
        '<select id="advBranch" class="form-control"' + (locked ? ' disabled' : '') + ' data-touched="' + (a ? '1' : '') + '" onchange="this.dataset.touched=\'1\'">' + opts + '</select>' +
        '<div style="font-size:0.74rem;color:var(--text-muted);margin-top:4px;">' +
          (locked ? 'Bon dicatat di cabang Anda.' : 'Bon dipotong dari gaji karyawan di cabang ini. Bawaan: cabang utama karyawan.') +
        '</div></div>';
    }
    function syncAdvanceBranch() {
      var sel = document.getElementById('advBranch');
      if (!sel || sel.disabled || sel.dataset.touched === '1') return;
      var id = (document.getElementById('advStaff') || {}).value;
      var b = (APP_STATE.data.barbers || []).find(function(x) { return x.id === id; });
      if (b && b.branch_id && sel.querySelector('option[value="' + b.branch_id + '"]')) sel.value = b.branch_id;
    }
    function syncAdvanceMonth() {
      var d = (document.getElementById('advDate') || {}).value || '';
      var m = document.getElementById('advMonth');
      if (!m || !/^\d{4}-\d{2}/.test(d)) return;
      m.min = d.slice(0, 7);
      if (!m.value || m.value < m.min) m.value = m.min;
    }
    function submitAdvanceForm(event, id) {
      event.preventDefault();
      var payload = {
        id: id || '',
        barber_id: document.getElementById('advStaff').value,
        amount: Number(document.getElementById('advAmt').value || 0),
        advance_date: document.getElementById('advDate').value,
        deduct_month: document.getElementById('advMonth').value,
        notes: document.getElementById('advNotes').value,
        branch_id: (document.getElementById('advBranch') || {}).value || ''
      };
      if (!payload.barber_id) { showToast('warning', 'Pilih karyawan terlebih dahulu.'); return; }
      if (document.getElementById('advBranch') && !payload.branch_id) { showToast('warning', 'Pilih cabang bon terlebih dahulu.'); return; }
      if (!(payload.amount > 0)) { showToast('warning', 'Nominal bon harus lebih dari 0.'); return; }
      closeModal();
      showLoading('Menyimpan bon...');
      google.script.run
        .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); reloadAdvances(); })
        .withFailureHandler(handleServerError)
        .saveEmployeeAdvance(APP_STATE.authToken, payload);
    }
    function toggleAdvanceRepaid(id, repaid) {
      var go = function() {
        showLoading('Menyimpan...');
        google.script.run
          .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); reloadAdvances(); })
          .withFailureHandler(handleServerError)
          .setEmployeeAdvanceRepaid(APP_STATE.authToken, id, repaid);
      };
      if (repaid && typeof Swal !== 'undefined' && Swal.fire) {
        Swal.fire({ title: 'Tandai bon lunas?', text: 'Pastikan karyawan sudah mengembalikan uang bon secara tunai. Bon ini tidak akan memotong gaji.', icon: 'question', showCancelButton: true, confirmButtonText: 'Ya, lunas', cancelButtonText: 'Batal' })
          .then(function(x) { if (x && x.isConfirmed) go(); });
      } else go();
    }
    function deleteAdvance(id) {
      var go = function() {
        showLoading('Menghapus bon...');
        google.script.run
          .withSuccessHandler(function(res) { hideLoading(); showToast('success', res.message); reloadAdvances(); })
          .withFailureHandler(handleServerError)
          .deleteEmployeeAdvance(APP_STATE.authToken, id);
      };
      if (typeof Swal !== 'undefined' && Swal.fire) {
        Swal.fire({ title: 'Hapus catatan bon?', text: 'Gunakan hapus hanya untuk catatan yang salah input. Bon yang sudah dikembalikan sebaiknya ditandai Lunas.', icon: 'warning', showCancelButton: true, confirmButtonColor: '#C2412F', confirmButtonText: 'Ya, hapus', cancelButtonText: 'Batal' })
          .then(function(x) { if (x && x.isConfirmed) go(); });
      } else if (confirm('Hapus catatan bon ini?')) go();
    }

    function renderExpensesPage() {
      var rows = APP_STATE.data.expenses.filter(inBranch).reverse().map(function(e) {
        return '<tr>' +
          '<td>' + escapeHtml(e.expense_date) + '</td>' +
          '<td>' + escapeHtml(getBranchName(e.branch_id)) + '</td>' +
          '<td><span class="badge badge-gray">' + escapeHtml(e.category) + '</span></td>' +
          '<td>' + escapeHtml(e.description) + '</td>' +
          '<td><strong style="color:var(--danger);">' + formatRupiah(e.amount) + '</strong></td>' +
          '<td>' +
            '<div style="display:flex;gap:6px;">' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="openExpenseModal(\'' + e.id + '\')">Edit</button>' +
              '<button type="button" class="btn btn-danger btn-sm" onclick="confirmDeleteExpense(\'' + e.id + '\')">Hapus</button>' +
            '</div>' +
          '</td>' +
        '</tr>';
      }).join('');

      var html =
        '<div class="card">' +
          '<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:16px;">' +
            '<h3 style="font-size:1.05rem;font-weight:800;">Catatan Pengeluaran Operasional</h3>' +
            '<button type="button" class="btn btn-primary btn-sm" onclick="openExpenseModal()"><i data-lucide="plus" style="width:15px;height:15px;"></i> Catat Pengeluaran</button>' +
          '</div>' +
          '<div class="table-responsive">' +
            '<table class="data-table">' +
              '<thead><tr><th>Tanggal</th><th>Cabang</th><th>Kategori</th><th>Keterangan</th><th>Nominal</th><th>Aksi</th></tr></thead>' +
              '<tbody>' + (rows || '<tr><td colspan="6" style="text-align:center;padding:24px;">Belum ada catatan pengeluaran.</td></tr>') + '</tbody>' +
            '</table>' +
          '</div>' +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;
    }

    function openExpenseModal(expId) {
      var e = expId ? APP_STATE.data.expenses.find(function(x) { return x.id === expId; }) : null;
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">' + (e ? 'Edit Pengeluaran' : 'Catat Pengeluaran Baru') + '</h3>' +
        '<form onsubmit="submitExpenseForm(event, \'' + (e ? e.id : '') + '\')">' +
          '<div class="form-group"><label class="form-label">Kategori</label>' +
            '<select id="expCat" class="form-control">' +
              '<option value="Alat & Perlengkapan Cukur" ' + (e && e.category === 'Alat & Perlengkapan Cukur' ? 'selected' : '') + '>Alat & Perlengkapan Cukur</option>' +
              '<option value="Sewa & Utilitas" ' + (e && e.category === 'Sewa & Utilitas' ? 'selected' : '') + '>Sewa & Utilitas (Listrik/Air/Wi-Fi)</option>' +
              '<option value="Belanja Stok Produk" ' + (e && e.category === 'Belanja Stok Produk' ? 'selected' : '') + '>Belanja Stok Produk</option>' +
              '<option value="Operasional Harian" ' + (e && e.category === 'Operasional Harian' ? 'selected' : '') + '>Operasional Harian & Kebersihan</option>' +
            '</select>' +
          '</div>' +
          branchSelectField('expBranch', e ? (e.branch_id || '') : (APP_STATE.branchFilter || ''), 'Cabang') +
          '<div class="form-group"><label class="form-label">Keterangan</label><input type="text" id="expDesc" class="form-control" value="' + escapeHtml(e ? e.description : '') + '" required></div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label">Nominal (Rp)</label><input type="number" min="1" id="expAmt" class="form-control" value="' + (e ? e.amount : '') + '" required></div>' +
            '<div class="form-group"><label class="form-label">Tanggal</label><input type="date" id="expDate" class="form-control" value="' + (e ? e.expense_date : APP_STATE.data.serverDate) + '" required></div>' +
          '</div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Pengeluaran</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function submitExpenseForm(event, expId) {
      event.preventDefault();
      var payload = {
        id: expId || '',
        branch_id: (document.getElementById('expBranch') || {}).value || '',
        category: document.getElementById('expCat').value,
        description: document.getElementById('expDesc').value,
        amount: Number(document.getElementById('expAmt').value),
        expense_date: document.getElementById('expDate').value
      };
      closeModal();
      showLoading('Menyimpan pengeluaran...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveExpense(APP_STATE.authToken, payload);
    }

    function confirmDeleteExpense(id) {
      Swal.fire({ title: 'Hapus Pengeluaran?', icon: 'warning', showCancelButton: true, confirmButtonColor: '#C2412F' }).then(function(res) {
        if (res.isConfirmed) {
          showLoading('Menghapus...');
          google.script.run
            .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
            .withFailureHandler(handleServerError)
            .deleteExpense(APP_STATE.authToken, id);
        }
      });
    }

    /* =========================================================================
       11. MODUL LAPORAN KEUANGAN & EXPORT CSV/PDF (KHUSUS OWNER)
       ========================================================================= */
    function reportRange() {
      var rf = APP_STATE.reportFilter;
      var serverDate = APP_STATE.data.serverDate || new Date().toISOString().slice(0, 10);

      var startDate = rf.startDate || serverDate;
      var endDate = rf.endDate || serverDate;
      if (rf.period === 'today') {
        startDate = serverDate;
        endDate = serverDate;
      } else if (rf.period === 'week') {
        var d7 = new Date(serverDate);
        d7.setDate(d7.getDate() - 6);
        startDate = d7.toISOString().slice(0, 10);
        endDate = serverDate;
      } else if (rf.period === 'month') {
        startDate = serverDate.slice(0, 7) + '-01';
        endDate = serverDate;
      }
      return [startDate, endDate];
    }

    function renderReportsPage() {
      var rf = APP_STATE.reportFilter, range = reportRange(), startDate = range[0], endDate = range[1];
      if (!historyReady(startDate)) return;

      var paidTrx = APP_STATE.data.transactions.filter(function(t) {
        var dt = String(t.created_at).slice(0, 10);
        return t.status === 'paid' && dt >= startDate && dt <= endDate && inBranch(t);
      });
      var trxIds = paidTrx.map(function(t) { return t.id; });
      var items = APP_STATE.data.transactionItems.filter(function(it) {
        return trxIds.indexOf(it.transaction_id) !== -1;
      });

      var totalOmzet = paidTrx.reduce(function(s, t) { return s + Number(t.total || 0); }, 0);
      var serviceOmzet = items.filter(function(i) { return i.item_type === 'service'; }).reduce(function(s, i) { return s + Number(i.subtotal || 0); }, 0);
      var productOmzet = items.filter(function(i) { return i.item_type === 'product'; }).reduce(function(s, i) { return s + Number(i.subtotal || 0); }, 0);
      var totalComm = items.reduce(function(s, i) { return s + Number(i.commission_amount || 0); }, 0);
      var totalExp = APP_STATE.data.expenses
        .filter(function(e) { return e.expense_date >= startDate && e.expense_date <= endDate && inBranch(e); })
        .reduce(function(s, e) { return s + Number(e.amount || 0); }, 0);
      var netProfit = totalOmzet - totalComm - totalExp;

      var methodSum = function(list) {
        var m = {};
        list.forEach(function(t) {
          var k = t.payment_method || 'Lainnya';
          if (!m[k]) m[k] = { count: 0, total: 0, tip: 0 };
          m[k].count++; m[k].total += Number(t.total || 0); m[k].tip += Number(t.tip_amount || 0);
        });
        return m;
      };
      var payByMethod = methodSum(paidTrx);

      var __bf = activeBranchFilter();
      var branchSummary = getActiveBranches().concat([{ id: '', name: 'Pusat / Umum' }]).map(function(br) {
        var bt = APP_STATE.data.transactions.filter(function(t) {
          var dt = String(t.created_at).slice(0, 10);
          return t.status === 'paid' && dt >= startDate && dt <= endDate && (t.branch_id || '') === br.id;
        });
        var ids = bt.map(function(t) { return t.id; });
        var comm = APP_STATE.data.transactionItems.filter(function(i) { return ids.indexOf(i.transaction_id) !== -1; })
          .reduce(function(a, i) { return a + Number(i.commission_amount || 0); }, 0);
        var om = bt.reduce(function(a, t) { return a + Number(t.total || 0); }, 0);
        var ex = APP_STATE.data.expenses.filter(function(e) { return e.expense_date >= startDate && e.expense_date <= endDate && (e.branch_id || '') === br.id; })
          .reduce(function(a, e) { return a + Number(e.amount || 0); }, 0);
        var bm = methodSum(bt);
        return { id: br.id, name: br.name, count: bt.length, omzet: om, comm: comm, exp: ex, net: om - comm - ex,
                 cash: (bm.Tunai || {}).total || 0, qris: (bm.QRIS || {}).total || 0 };
      }).filter(function(r) { return (r.id !== '' || r.count || r.exp) && (!__bf || r.id === __bf); });
      var branchSummaryRows = branchSummary.map(function(r) {
        return '<tr><td><strong>' + escapeHtml(r.name) + '</strong></td><td>' + r.count + '</td><td>' + formatRupiah(r.omzet) + '</td><td>' + formatRupiah(r.cash) + '</td><td>' + formatRupiah(r.qris) + '</td><td>' + formatRupiah(r.comm) + '</td><td>' + formatRupiah(r.exp) + '</td><td><strong>' + formatRupiah(r.net) + '</strong></td></tr>';
      }).join('');

      var barberStats = APP_STATE.data.barbers.concat((APP_STATE.data.archivedBarbers || []).filter(function(b) {
        return items.some(function(i) { return i.barber_id === b.id; });
      })).filter(function(b) {
        return !__bf || b.branch_id === __bf || items.some(function(i) { return i.barber_id === b.id; });
      }).map(function(b) {
        var bItems = items.filter(function(i) { return i.item_type === 'service' && i.barber_id === b.id; });
        var omzet = bItems.reduce(function(s, i) { return s + Number(i.subtotal || 0); }, 0);
        var comm = items.filter(function(i) { return i.barber_id === b.id; }).reduce(function(s, i) { return s + Number(i.commission_amount || 0); }, 0);
        return { name: b.name, count: bItems.length, omzet: omzet, comm: comm };
      });

      var barberRows = barberStats.map(function(st) {
        return '<tr><td><strong>' + escapeHtml(st.name) + '</strong></td><td>' + st.count + ' layanan</td><td>' + formatRupiah(st.omzet) + '</td><td>' + formatRupiah(st.comm) + '</td></tr>';
      }).join('');

      var filterHtml =
        '<div class="card" style="margin-bottom:16px;">' +
          '<div style="display:flex;flex-wrap:wrap;justify-content:space-between;align-items:center;gap:12px;">' +
            '<div style="display:flex;flex-wrap:wrap;gap:6px;">' +
              '<button type="button" class="btn ' + (rf.period === 'today' ? 'btn-primary' : 'btn-secondary') + ' btn-sm" onclick="setReportPeriod(\'today\')">Hari Ini</button>' +
              '<button type="button" class="btn ' + (rf.period === 'week' ? 'btn-primary' : 'btn-secondary') + ' btn-sm" onclick="setReportPeriod(\'week\')">7 Hari</button>' +
              '<button type="button" class="btn ' + (rf.period === 'month' ? 'btn-primary' : 'btn-secondary') + ' btn-sm" onclick="setReportPeriod(\'month\')">Bulan Ini</button>' +
              '<input type="date" class="form-control" style="width:auto;min-height:36px;" value="' + startDate + '" onchange="setReportCustomDate(\'start\', this.value)">' +
              '<input type="date" class="form-control" style="width:auto;min-height:36px;" value="' + endDate + '" onchange="setReportCustomDate(\'end\', this.value)">' +
            '</div>' +
            '<div style="display:flex;gap:8px;">' +
              '<button type="button" class="btn btn-soft btn-sm" onclick="exportReportCsv()"><i data-lucide="download" style="width:14px;height:14px;"></i> Export CSV</button>' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="window.print()"><i data-lucide="printer" style="width:14px;height:14px;"></i> Cetak / PDF</button>' +
            '</div>' +
          '</div>' +
        '</div>';

      // Barber: laporan pribadi (omzet jasa & komisi sendiri), tanpa laba bersih / rekap cabang
      if (APP_STATE.currentUser && APP_STATE.currentUser.role === 'barber') {
        document.getElementById('pageTitle').textContent = 'Laporan Saya';
        document.getElementById('pageSubtitle').textContent = 'Omzet jasa & komisi Anda sendiri';
        var tt = document.getElementById('topbarTitle'); if (tt) tt.textContent = 'Laporan Saya';
        document.getElementById('mainContent').innerHTML = filterHtml + myReportHtml(paidTrx, items, startDate, endDate);
        return;
      }

      var html = filterHtml +
        '<div class="kpi-grid">' +
          '<div class="card"><div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">TOTAL OMZET (' + startDate + ' s/d ' + endDate + ')</div><div style="font-size:1.35rem;font-weight:800;margin-top:6px;">' + formatRupiah(totalOmzet) + '</div><div style="font-size:0.75rem;color:var(--text-muted);">Jasa: ' + formatRupiah(serviceOmzet) + ' • Produk: ' + formatRupiah(productOmzet) + '</div></div>' +
          '<div class="card"><div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">TOTAL KOMISI BARBER</div><div style="font-size:1.35rem;font-weight:800;margin-top:6px;color:#9A6420;">' + formatRupiah(totalComm) + '</div><div style="font-size:0.75rem;color:var(--text-muted);">Dari ' + paidTrx.length + ' transaksi paid</div></div>' +
          '<div class="card"><div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">TOTAL PENGELUARAN</div><div style="font-size:1.35rem;font-weight:800;margin-top:6px;color:var(--danger);">' + formatRupiah(totalExp) + '</div><div style="font-size:0.75rem;color:var(--text-muted);">Biaya operasional tercatat</div></div>' +
          '<div class="card"><div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">LABA BERSIH (NET PROFIT)</div><div style="font-size:1.35rem;font-weight:800;margin-top:6px;color:var(--primary);">' + formatRupiah(netProfit) + '</div><div style="font-size:0.75rem;color:var(--text-muted);">Omzet - Komisi - Pengeluaran</div></div>' +
        '</div>' +

        paymentMethodHtml(payByMethod, totalOmzet) +

        '<div class="card" style="margin-bottom:16px;">' +
          '<h3 style="font-size:1rem;font-weight:800;margin-bottom:12px;">Rekap per Cabang</h3>' +
          '<div class="table-responsive"><table class="data-table">' +
            '<thead><tr><th>Cabang</th><th>Transaksi</th><th>Omzet</th><th>Tunai</th><th>QRIS</th><th>Komisi</th><th>Pengeluaran</th><th>Laba Bersih</th></tr></thead>' +
            '<tbody>' + (branchSummaryRows || '<tr><td colspan="8" style="text-align:center;">Belum ada data.</td></tr>') + '</tbody>' +
          '</table></div>' +
        '</div>' +

        '<div class="grid-2">' +
          '<div class="card">' +
            '<h3 style="font-size:1rem;font-weight:800;margin-bottom:12px;">Grafik Performa Omzet per Barber</h3>' +
            '<div style="height:240px;position:relative;"><canvas id="reportBarberChart"></canvas></div>' +
          '</div>' +
          '<div class="card">' +
            '<h3 style="font-size:1rem;font-weight:800;margin-bottom:12px;">Rincian Kinerja Barber</h3>' +
            '<div class="table-responsive">' +
              '<table class="data-table">' +
                '<thead><tr><th>Barber</th><th>Jumlah Layanan</th><th>Omzet Jasa</th><th>Komisi</th></tr></thead>' +
                '<tbody>' + (barberRows || '<tr><td colspan="4" style="text-align:center;">Belum ada data.</td></tr>') + '</tbody>' +
              '</table>' +
            '</div>' +
          '</div>' +
        '</div>';

      document.getElementById('mainContent').innerHTML = html;

      var ctx = document.getElementById('reportBarberChart');
      if (ctx && typeof Chart !== 'undefined') {
        APP_STATE.charts.repBrb = new Chart(ctx, {
          type: 'bar',
          data: {
            labels: barberStats.map(function(s) { return s.name; }),
            datasets: [{
              label: 'Omzet Jasa (Rp)',
              data: barberStats.map(function(s) { return s.omzet; }),
              backgroundColor: '#2563EB',
              borderRadius: 6
            }]
          },
          options: {
            responsive: true,
            maintainAspectRatio: false,
            plugins: { legend: { display: false } },
            scales: { y: { beginAtZero: true } }
          }
        });
      }
    }

    /* Rekap metode pembayaran: Tunai & QRIS selalu tampil, metode lain hanya bila ada transaksinya */
    function paymentMethodHtml(by, totalOmzet) {
      var order = ['Tunai', 'QRIS'];
      Object.keys(by).forEach(function(k) { if (order.indexOf(k) === -1) order.push(k); });
      var icons = { Tunai: 'banknote', QRIS: 'qr-code' };
      var pct = function(v) { return totalOmzet > 0 ? Math.round(v / totalOmzet * 100) : 0; };
      var card = function(k) {
        var m = by[k] || { count: 0, total: 0, tip: 0 };
        var main = k === 'Tunai' || k === 'QRIS';
        return '<div class="card pay-card' + (main ? ' pay-main' : '') + '">' +
          '<div class="pay-top"><span class="pay-ic"><i data-lucide="' + (icons[k] || 'credit-card') + '"></i></span>' +
            '<span class="pay-nm">' + escapeHtml(k) + '</span><span class="pay-pct">' + pct(m.total) + '%</span></div>' +
          '<div class="pay-val">' + formatRupiah(m.total) + '</div>' +
          '<div class="pay-sub">' + m.count + ' transaksi' + (m.tip > 0 ? ' &middot; tip ' + formatRupiah(m.tip) : '') + '</div>' +
          '<div class="pay-bar"><i style="width:' + pct(m.total) + '%"></i></div>' +
        '</div>';
      };
      return '<div style="margin-bottom:16px;">' +
        '<h3 style="font-size:1rem;font-weight:800;margin:0 2px 10px;">Metode Pembayaran</h3>' +
        '<div class="pay-grid">' + order.map(card).join('') + '</div>' +
        '<div style="font-size:0.74rem;color:var(--text-muted);margin:8px 2px 0;">Nilai per metode dari total transaksi (sama dengan omzet); tip dicatat terpisah.</div>' +
      '</div>';
    }

    function myReportHtml(paidTrx, items, startDate, endDate) {
      var trxById = {};
      paidTrx.forEach(function(t) { trxById[t.id] = t; });
      var svc = items.filter(function(i) { return i.item_type === 'service'; });
      var sum = function(arr, k) { return arr.reduce(function(s, i) { return s + Number(i[k] || 0); }, 0); };
      var omzet = sum(svc, 'subtotal'), comm = sum(items, 'commission_amount'), prodComm = comm - sum(svc, 'commission_amount');
      var count = svc.reduce(function(s, i) { return s + Number(i.qty || 1); }, 0);
      var trxCount = Object.keys(svc.reduce(function(o, i) { o[i.transaction_id] = 1; return o; }, {})).length;

      function group(keyFn) {
        var g = {};
        items.forEach(function(i) {
          var k = keyFn(i); if (!g[k]) g[k] = { omzet: 0, comm: 0, count: 0 };
          if (i.item_type === 'service') { g[k].omzet += Number(i.subtotal || 0); g[k].count += Number(i.qty || 1); }
          g[k].comm += Number(i.commission_amount || 0);
        });
        return g;
      }
      var byBranch = group(function(i) { var t = trxById[i.transaction_id]; return (t && t.branch_id) || ''; });
      var byDay = group(function(i) { var t = trxById[i.transaction_id]; return t ? String(t.created_at).slice(0, 10) : ''; });
      var rowsOf = function(g, labelFn, sortDesc) {
        var keys = Object.keys(g).sort(); if (sortDesc) keys.reverse();
        return keys.map(function(k) {
          return '<tr><td><strong>' + escapeHtml(labelFn(k)) + '</strong></td><td>' + g[k].count + ' layanan</td><td>' + formatRupiah(g[k].omzet) + '</td><td><strong>' + formatRupiah(g[k].comm) + '</strong></td></tr>';
        }).join('') || '<tr><td colspan="4" style="text-align:center;color:var(--text-muted);">Belum ada layanan pada periode ini.</td></tr>';
      };
      var table = function(title, first, rows) {
        return '<div class="card" style="margin-bottom:16px;"><h3 style="font-size:1rem;font-weight:800;margin-bottom:12px;">' + title + '</h3>' +
          '<div class="table-responsive"><table class="data-table"><thead><tr><th>' + first + '</th><th>Layanan</th><th>Omzet Jasa</th><th>Komisi</th></tr></thead>' +
          '<tbody>' + rows + '</tbody></table></div></div>';
      };
      var kpi = function(label, val, sub, color) {
        return '<div class="card"><div style="font-size:0.78rem;font-weight:700;color:var(--text-muted);">' + label + '</div><div style="font-size:1.35rem;font-weight:800;margin-top:6px;' + (color ? 'color:' + color + ';' : '') + '">' + val + '</div><div style="font-size:0.75rem;color:var(--text-muted);">' + sub + '</div></div>';
      };
      var multiBranch = Object.keys(byBranch).length > 1;
      return '<div class="kpi-grid">' +
          kpi('OMZET JASA SAYA (' + startDate + ' s/d ' + endDate + ')', formatRupiah(omzet), 'Dari layanan yang Anda kerjakan') +
          kpi('KOMISI SAYA', formatRupiah(comm), prodComm > 0 ? 'Termasuk komisi produk ' + formatRupiah(prodComm) : 'Akumulasi komisi pada periode ini', '#9A6420') +
          kpi('JUMLAH LAYANAN', count + ' layanan', 'Dari ' + trxCount + ' transaksi') +
          kpi('RATA-RATA KOMISI', formatRupiah(count ? Math.round((comm - prodComm) / count) : 0), 'Per layanan') +
        '</div>' +
        (multiBranch ? table('Rincian per Cabang', 'Cabang', rowsOf(byBranch, function(k) { return k ? getBranchName(k) : 'Pusat / Umum'; })) : '') +
        table('Rincian per Hari', 'Tanggal', rowsOf(byDay, function(k) { return k; }, true)) +
        '<div style="font-size:0.78rem;color:var(--text-muted);">Gaji pokok, bonus, dan potongan bon ada di menu Gaji &amp; Komisi.</div>';
    }

    function setReportPeriod(p) {
      APP_STATE.reportFilter.period = p;
      renderReportsPage();
    }

    function setReportCustomDate(which, val) {
      APP_STATE.reportFilter.period = 'custom';
      if (which === 'start') APP_STATE.reportFilter.startDate = val;
      else APP_STATE.reportFilter.endDate = val;
      renderReportsPage();
    }

    function exportReportCsv() {
      if (!historyReady(HISTORY_ALL, exportReportCsv)) return; // CSV berisi seluruh transaksi
      var rows = [['Invoice', 'Tanggal', 'Cabang', 'Pelanggan', 'Subtotal', 'Diskon', 'Total', 'Metode', 'Status']];
      APP_STATE.data.transactions.filter(inBranch).forEach(function(t) {
        rows.push([
          t.invoice_no,
          String(t.created_at).slice(0, 10),
          '"' + getBranchName(t.branch_id).replace(/"/g, '""') + '"',
          '"' + getCustomerName(t.customer_id).replace(/"/g, '""') + '"',
          t.subtotal,
          t.discount_total,
          t.total,
          t.payment_method,
          t.status
        ]);
      });
      var csvContent = 'data:text/csv;charset=utf-8,' + rows.map(function(e) { return e.join(','); }).join('\n');
      var encodedUri = encodeURI(csvContent);
      var link = document.createElement('a');
      link.setAttribute('href', encodedUri);
      link.setAttribute('download', 'Laporan_BarberSync_Pro.csv');
      document.body.appendChild(link);
      link.click();
      document.body.removeChild(link);
    }

    /* =========================================================================
       12. MODUL PENGATURAN & MANAJEMEN AKUN (KHUSUS OWNER)
       ========================================================================= */
    /* Empat tab. Semua panel tetap ada di halaman (hanya disembunyikan), jadi isian yang belum disimpan
       tidak hilang saat pindah tab. Tiap tab punya tombol simpan sendiri dan tidak memuat ulang halaman. */
    var SET_TABS = [['identity', 'Identitas'], ['receipt', 'Struk'], ['card', 'Kartu Member'], ['users', 'Akun']];
    var SET_IDENTITY_KEYS = ['shop_name', 'shop_address', 'shop_phone', 'logo_url'];
    function settingsDirty() {
      var d = APP_STATE.setDirty || {};
      return APP_STATE.activePage === 'settings' && !!document.getElementById('setTabs') && !!(d.identity || d.receipt || d.card);
    }
    function markSettingsDirty(tab, on) {
      APP_STATE.setDirty = APP_STATE.setDirty || {};
      APP_STATE.setDirty[tab] = on !== false;
      settingsTabsRefresh();
    }
    function settingsTabsRefresh() {
      var cur = APP_STATE.settingsTab || 'identity', d = APP_STATE.setDirty || {};
      SET_TABS.forEach(function(t) {
        var b = document.getElementById('setTab-' + t[0]), pn = document.getElementById('setPanel-' + t[0]), nt = document.getElementById('setNote-' + t[0]);
        if (b) { b.classList.toggle('on', t[0] === cur); b.setAttribute('aria-selected', t[0] === cur ? 'true' : 'false'); b.innerHTML = t[1] + (d[t[0]] ? '<span class="set-dot" title="Belum disimpan"></span>' : ''); }
        if (pn) pn.classList.toggle('hidden', t[0] !== cur);
        if (nt) nt.textContent = d[t[0]] ? 'Ada perubahan yang belum disimpan.' : '';
      });
    }
    function setSettingsTab(t) { APP_STATE.settingsTab = t; settingsTabsRefresh(); window.scrollTo(0, 0); }
    // simpan sebagian pengaturan toko; tab lain yang sedang diisi tidak disentuh
    function saveSettingsPart(tab, payload) {
      showLoading('Menyimpan pengaturan...');
      google.script.run
        .withSuccessHandler(function(r) {
          hideLoading();
          Object.assign(APP_STATE.data.settings = APP_STATE.data.settings || {}, payload);
          markSettingsDirty(tab, false);
          if (typeof applyBrandLogos === 'function') applyBrandLogos();
          drawReceiptPreview(); cardPreview();
          showToast('success', r.message);
        })
        .withFailureHandler(handleServerError)
        .saveShopSettings(APP_STATE.authToken, payload);
    }
    function pickSettings(identity) {
      var f = readShopSettingsForm(), o = {};
      Object.keys(f).forEach(function(k) { if ((SET_IDENTITY_KEYS.indexOf(k) >= 0) === identity) o[k] = f[k]; });
      return o;
    }
    function submitShopIdentity(event) { event.preventDefault(); saveSettingsPart('identity', pickSettings(true)); }
    function submitReceiptFormat(event) { event.preventDefault(); saveSettingsPart('receipt', pickSettings(false)); }
    window.addEventListener('beforeunload', function(e) { if (settingsDirty() || permDirty()) { e.preventDefault(); e.returnValue = ''; } });

    function renderSettingsPage() {
      var s = APP_STATE.data.settings || {};
      // digambar ulang saat halaman ini masih terbuka (mis. setelah menyimpan akun): kembalikan isian yang belum disimpan
      var keep = null, keepDraft = null;
      if (document.getElementById('setTabs')) {
        keep = {};
        ['identity', 'receipt', 'card'].forEach(function(t) {
          if (!(APP_STATE.setDirty || {})[t]) return;
          document.querySelectorAll('#setPanel-' + t + ' [id]').forEach(function(el) {
            if (/^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName) && el.type !== 'file') keep[el.id] = el.type === 'checkbox' ? el.checked : el.value;
          });
          if (t === 'card') keepDraft = APP_STATE.cardDraft;
        });
      } else APP_STATE.setDirty = {};

      var roleName = { owner: 'Owner', manager: 'Manajer', admin: 'Kasir', barber: 'Barber' };
      var userRows = APP_STATE.data.users.map(function(u) {
        return '<tr>' +
          '<td><strong>' + escapeHtml(u.name) + '</strong></td>' +
          '<td>' + escapeHtml(u.email) + '</td>' +
          '<td><span class="badge badge-blue">' + escapeHtml(roleName[u.role] || u.role) + '</span></td>' +
          '<td><span class="badge ' + (u.status === 'active' ? 'badge-green' : 'badge-red') + '">' + escapeHtml(statusLabel(u.status)) + '</span></td>' +
          '<td>' +
            '<div style="display:flex;gap:8px;">' +
              '<button type="button" class="btn btn-secondary btn-sm" onclick="openUserModal(\'' + u.id + '\')">Edit</button>' +
              '<button type="button" class="btn btn-danger btn-sm" onclick="confirmDeleteUser(\'' + u.id + '\')">Hapus</button>' +
            '</div>' +
          '</td>' +
        '</tr>';
      }).join('');
      var head = function(title, sub) { return '<h3 class="set-h">' + title + '</h3>' + (sub ? '<p class="set-p">' + sub + '</p>' : ''); };
      var foot = function(tab, btns) { return '<div class="set-foot">' + btns + '<span class="set-note" id="setNote-' + tab + '" role="status"></span></div>'; };
      var panel = function(tab, inner) { return '<div id="setPanel-' + tab + '" role="tabpanel" aria-labelledby="setTab-' + tab + '" class="hidden"' + (tab === 'users' ? '' : ' oninput="markSettingsDirty(\'' + tab + '\')" onchange="markSettingsDirty(\'' + tab + '\')"') + '>' + inner + '</div>'; };

      var identity = '<form class="card" onsubmit="submitShopIdentity(event)">' + head('Identitas Barbershop', 'Tampil di aplikasi, struk, dan kartu member.') +
        '<div class="set-cols"><div>' +
          '<div class="form-group"><label class="form-label" for="setShopName">Nama Barbershop</label><input type="text" id="setShopName" class="form-control" oninput="drawReceiptPreview()" value="' + escapeHtml(s.shop_name || '') + '" required></div>' +
          '<div class="form-group"><label class="form-label" for="setShopAddr">Alamat Lengkap</label><input type="text" id="setShopAddr" class="form-control" oninput="drawReceiptPreview()" value="' + escapeHtml(s.shop_address || '') + '"></div>' +
          '<div class="form-group"><label class="form-label" for="setShopPhone">Nomor WhatsApp Toko</label><input type="tel" id="setShopPhone" class="form-control" oninput="drawReceiptPreview()" value="' + escapeHtml(s.shop_phone || '') + '"></div>' +
        '</div><div>' +
          '<div class="form-group"><div class="form-label">Logo Toko (opsional)</div>' +
            '<input type="hidden" id="setLogoUrl" value="' + escapeHtml(s.logo_url || '') + '">' +
            '<div class="logo-up">' +
              '<div class="logo-prev" id="logoPrev"></div>' +
              '<div class="logo-up-side">' +
                '<div style="display:flex;gap:8px;flex-wrap:wrap;">' +
                  '<label class="btn btn-secondary btn-sm" style="cursor:pointer;margin:0;"><i data-lucide="upload" style="width:14px;height:14px;"></i> Unggah Logo<input type="file" accept="image/*" style="display:none;" onchange="onLogoPicked(this)"></label>' +
                  '<button type="button" class="btn btn-secondary btn-sm" id="logoRemove" onclick="clearLogo()">Hapus Logo</button>' +
                '</div>' +
                '<label class="logo-chk"><input type="checkbox" id="logoRmBg" onchange="logoApply()"> Hapus latar putih otomatis</label>' +
              '</div>' +
            '</div>' +
            '<div class="att-hint">Terbaik: PNG berlatar transparan. Tanpa logo, dipakai logo BarberSync Pro.</div>' +
            '<details class="pr-how" style="margin-top:8px;"><summary>Atau pakai link gambar</summary><input type="text" id="setLogoLink" aria-label="Link gambar logo" class="form-control" style="margin-top:8px;" placeholder="https://..." value="' + escapeHtml(/^https?:/i.test(s.logo_url || '') ? s.logo_url : '') + '" oninput="onLogoLink(this.value)"></details></div>' +
        '</div></div>' + foot('identity', '<button type="submit" class="btn btn-primary">Simpan Identitas</button>') + '</form>';

      var receipt = '<form class="card" onsubmit="submitReceiptFormat(event)">' + head('Format Struk') +
        '<div class="set-cols"><div class="set-view"><div class="rc-preview" id="rcPreview"></div></div><div>' +
          '<div class="form-group"><label class="form-label" for="setPaper">Lebar kertas</label><select id="setPaper" class="form-control" onchange="drawReceiptPreview()">' +
            '<option value="80"' + (s.receipt_paper !== '58' ? ' selected' : '') + '>80 mm (standar)</option>' +
            '<option value="58"' + (s.receipt_paper === '58' ? ' selected' : '') + '>58 mm (printer mini)</option></select></div>' +
          '<div class="form-group"><div class="form-label">Tampilkan di struk</div>' +
            '<label class="set-check"><input type="checkbox" id="setShowLogo" onchange="drawReceiptPreview()"' + (s.receipt_show_logo !== '0' ? ' checked' : '') + '> Logo</label>' +
            '<label class="set-check"><input type="checkbox" id="setShowCashier" onchange="drawReceiptPreview()"' + (s.receipt_show_cashier !== '0' ? ' checked' : '') + '> Nama kasir</label>' +
            (planAllows('loyalty') ? '<label class="set-check"><input type="checkbox" id="setShowPoints" onchange="drawReceiptPreview()"' + (s.receipt_show_points !== '0' ? ' checked' : '') + '> Poin pelanggan</label>' : '') + '</div>' +
          '<div class="form-group"><label class="form-label" for="setHeader">Teks atas struk (opsional)</label><textarea id="setHeader" class="form-control" rows="2" maxlength="200" placeholder="Contoh: IG @namatoko &middot; Buka 09.00-21.00" onfocus="receiptPreviewScroll(0)" oninput="drawReceiptPreview()">' + escapeHtml(s.receipt_header || '') + '</textarea></div>' +
          '<div class="form-group"><label class="form-label" for="setFooter">Teks bawah struk</label><textarea id="setFooter" class="form-control" rows="2" maxlength="300" onfocus="receiptPreviewScroll(1)" oninput="drawReceiptPreview();receiptPreviewScroll(1)">' + escapeHtml(s.receipt_footer || '') + '</textarea></div>' +
          '<div class="att-hint">Alamat dan telepon di struk mengikuti data cabang (menu Multi Cabang). Kalau cabang belum diisi, dipakai data di tab Identitas.</div>' +
        '</div></div>' + foot('receipt', '<button type="submit" class="btn btn-primary">Simpan Format Struk</button>') + '</form>';

      var users = '<div class="card">' +
        '<div style="display:flex;justify-content:space-between;align-items:center;gap:12px;margin-bottom:14px;">' +
          '<h3 class="set-h" style="margin:0;">Akun Pengguna</h3>' +
          '<button type="button" class="btn btn-primary btn-sm" onclick="openUserModal()"><i data-lucide="user-plus" style="width:15px;height:15px;"></i> Tambah Akun</button>' +
        '</div>' +
        '<div class="table-responsive"><table class="data-table">' +
          '<thead><tr><th>Nama</th><th>Email</th><th>Jabatan</th><th>Status</th><th>Aksi</th></tr></thead>' +
          '<tbody>' + (userRows || '<tr><td colspan="5">Tidak ada data akun.</td></tr>') + '</tbody>' +
        '</table></div></div>';

      document.getElementById('mainContent').innerHTML = '<div class="set-page">' +
        '<div class="pr-tabs set-tabs" id="setTabs" role="tablist" aria-label="Bagian pengaturan">' +
          SET_TABS.map(function(t) { return '<button type="button" role="tab" id="setTab-' + t[0] + '" aria-controls="setPanel-' + t[0] + '" onclick="setSettingsTab(\'' + t[0] + '\')">' + t[1] + '</button>'; }).join('') + '</div>' +
        panel('identity', identity) + panel('receipt', receipt) + panel('card', memberCardDesignHtml(foot)) + panel('users', users) + '</div>';
      if (keep) Object.keys(keep).forEach(function(id) { var el = document.getElementById(id); if (el) { if (el.type === 'checkbox') el.checked = keep[id]; else el.value = keep[id]; } });
      settingsTabsRefresh(); drawReceiptPreview(); logoPreviewRefresh(); cardDesignInit(keepDraft);
    }
    // di HP pratinjau struk pendek dan bisa digulir: 0 = bagian atas, 1 = bagian bawah
    function receiptPreviewScroll(end) { var b = document.getElementById('rcPreview'); if (b) b.scrollTop = end ? b.scrollHeight : 0; }

    /* ---------- Hak Akses ---------- */
    var PERM_ROLES = { manager: 'Manajer', admin: 'Kasir', barber: 'Barber' };
    var PERM_TABS = [['manager', 'Manajer'], ['admin', 'Kasir'], ['barber', 'Barber'], ['user', 'Per Orang'], ['log', 'Log']];
    // [id, nama menu, penjelasan] ; penjelasan bisa berbeda per jabatan
    var PERM_GROUPS = [
      ['Operasional', [
        ['dashboard', 'Dashboard', 'Ringkasan omzet dan antrean hari ini'],
        ['pos', 'Kasir (POS)', { manager: 'Membuat transaksi, melihat Riwayat Transaksi, dan membatalkan (void)', all: 'Membuat transaksi dan melihat Riwayat Transaksi' }],
        ['booking', 'Booking', 'Melihat dan mengatur reservasi pelanggan'],
        ['queue', 'Antrean', 'Mengatur antrean pelanggan yang datang langsung'],
        ['schedule', 'Jadwal', { manager: 'Melihat jam kerja dan hari libur staf. Hanya Owner yang bisa mengubah', all: 'Melihat jam kerja dan hari liburnya sendiri. Hanya Owner yang bisa mengubah' }],
        ['booking_slots', 'Slot Booking', 'Mengatur kuota booking miliknya sendiri. Butuh izin Jadwal']]],
      ['Data', [
        ['customers', 'Pelanggan', { manager: 'Melihat, mengubah, menggabungkan, dan mengarsipkan pelanggan', all: 'Melihat dan mengubah data pelanggan' }],
        ['barbers', 'Data Barber', 'Mengubah data staf, gaji, komisi, dan akun login kasir/barber'],
        ['services', 'Layanan', 'Mengubah daftar layanan dan harganya'],
        ['products', 'Produk', { manager: 'Mengubah produk, harga modal, dan stok', all: 'Melihat produk dan menambah/mengurangi stok' }]]],
      ['Keuangan', [
        ['commissions', 'Gaji & Komisi', { manager: 'Melihat dan mencatat gaji staf di cabangnya', all: 'Melihat gaji dan komisinya sendiri' }],
        ['advances', 'Bon Karyawan', 'Mencatat dan menyetujui bon staf di cabangnya'],
        ['expenses', 'Pengeluaran', 'Mencatat dan melihat pengeluaran'],
        ['reports', 'Laporan', 'Melihat omzet, pengeluaran, dan laba']]]
    ];
    function permSaved(role) {
      var p = (APP_STATE.data.permissions || []).find(function(x) { return x.role === role; });
      return permClean(role, p ? String(p.allowed_modules || '') : defaultModules(role).join(','));
    }
    // urut dan hanya modul yang berlaku untuk jabatan itu; 'all' (simpanan lama) = menu yang memang tampil untuk jabatan itu
    function permClean(role, str) {
      var arr = String(str).split(',');
      return (ROLE_MODULES[role] || []).filter(function(m) {
        if (str !== 'all') return arr.indexOf(m) !== -1;
        var t = MENU_CONFIG.find(function(x) { return x.id === m; });
        return !t || t.roles.indexOf(role) !== -1;
      });
    }
    function permUsers() { return (APP_STATE.data.users || []).filter(function(u) { return PERM_ROLES[u.role]; }); }
    function permUserSaved(u) {
      var own = (APP_STATE.data.userPermissions || []).find(function(x) { return x.user_id === u.id; });
      return { custom: !!own, mods: own ? permClean(u.role, String(own.allowed_modules || '')) : permSaved(u.role) };
    }
    // isian yang belum disimpan: { role: {manager: [...]}, user: {id: {custom, mods}} }
    function permDraft() { return APP_STATE.permDraft = APP_STATE.permDraft || { role: {}, user: {} }; }
    function permDirtyRole(r) { var d = (APP_STATE.permDraft || { role: {} }).role[r]; return !!d && d.join() !== permSaved(r).join(); }
    function permDirtyUser(u) {
      var d = (APP_STATE.permDraft || { user: {} }).user[u.id]; if (!d) return false;
      var o = permUserSaved(u);
      return d.custom !== o.custom || (d.custom && d.mods.join() !== o.mods.join());
    }
    function permDirty() {
      return APP_STATE.activePage === 'permissions' && !!APP_STATE.permDraft && (Object.keys(PERM_ROLES).some(permDirtyRole) || permUsers().some(permDirtyUser));
    }
    function setPermTab(t) { APP_STATE.permTab = t; renderPermissionsPage(); window.scrollTo(0, 0); }
    function permCurrent() {
      var t = APP_STATE.permTab;
      if (PERM_ROLES[t]) return { role: t, mods: permDraft().role[t] || permSaved(t), put: function(m) { permDraft().role[t] = m; } };
      var u = permUsers().find(function(x) { return x.id === APP_STATE.permUserId; });
      var d = permDraft().user[u.id] || permUserSaved(u);
      return { role: u.role, mods: d.mods, custom: d.custom, user: u, put: function(m, c) { permDraft().user[u.id] = { custom: c === undefined ? d.custom : c, mods: m }; } };
    }
    function togglePerm(id, on) {
      var c = permCurrent(), set = c.mods.filter(function(m) { return m !== id; });
      if (on) set.push(id);
      // Slot Booking ada di dalam halaman Jadwal
      if (id === 'booking_slots' && on && set.indexOf('schedule') === -1) set.push('schedule');
      if (id === 'schedule' && !on) set = set.filter(function(m) { return m !== 'booking_slots'; });
      c.put(permClean(c.role, set.join(',')));
      permRefresh();
    }
    function permAll(on) { var c = permCurrent(); c.put(on ? ROLE_MODULES[c.role].slice() : []); permRefresh(); }
    function permSetCustom(on) {
      var c = permCurrent(), o = permUserSaved(c.user);
      c.put(on ? c.mods : (o.custom ? c.mods : permSaved(c.role)), on);
      renderPermissionsPage();
    }
    function permUndo() { APP_STATE.permDraft = null; renderPermissionsPage(); }
    // perbarui centang dan status tanpa menggambar ulang, supaya fokus dan posisi layar tidak pindah
    function permRefresh() {
      var c = PERM_ROLES[APP_STATE.permTab] || (APP_STATE.permTab === 'user' && permUsers().length) ? permCurrent() : null;
      if (c) document.querySelectorAll('.pm-row input').forEach(function(el) { el.checked = c.mods.indexOf(el.value) !== -1; });
      var cnt = document.getElementById('pmCount'); if (c && cnt) cnt.textContent = c.mods.length + ' dari ' + ROLE_MODULES[c.role].length + ' menu';
      PERM_TABS.forEach(function(t) {
        var d = PERM_ROLES[t[0]] ? permDirtyRole(t[0]) : t[0] === 'user' && permUsers().some(permDirtyUser), b = document.getElementById('pmTab-' + t[0]);
        if (b) b.innerHTML = t[1] + (d ? '<span class="set-dot" title="Belum disimpan"></span>' : '');
      });
      var dirty = permDirty(), f = document.getElementById('pmFoot');
      if (f) { f.classList.toggle('on', dirty); f.classList.toggle('hidden', APP_STATE.permTab === 'log' && !dirty); document.getElementById('pmSave').disabled = !dirty; document.getElementById('pmUndo').classList.toggle('hidden', !dirty);
        document.getElementById('pmNote').textContent = dirty ? 'Ada perubahan yang belum disimpan' : ''; }
    }
    function savePerms() {
      var d = permDraft(), roles = Object.keys(PERM_ROLES).filter(permDirtyRole), users = permUsers().filter(permDirtyUser), jobs = [];
      if (roles.length) {
        var payload = {};
        // versi database lama menghapus jabatan yang tidak dikirim, jadi semuanya selalu dikirim
        payload.owner = 'all';
        Object.keys(PERM_ROLES).forEach(function(r) { payload[r] = (roles.indexOf(r) !== -1 ? d.role[r] : permSaved(r)).join(','); });
        jobs.push(function(run) { run.savePermissions(APP_STATE.authToken, payload); });
      }
      users.forEach(function(u) {
        var x = d.user[u.id];
        jobs.push(function(run) { if (x.custom) run.saveUserPermissions(APP_STATE.authToken, { user_id: u.id, modules: x.mods }); else run.resetUserPermissions(APP_STATE.authToken, u.id); });
      });
      if (!jobs.length) return;
      showLoading('Menyimpan hak akses...');
      var next = function() {
        var job = jobs.shift();
        if (!job) { APP_STATE.permDraft = null; hideLoading(); APP_STATE.syncToast = 'Hak akses disimpan. Berlaku setelah staf membuka ulang aplikasi.'; refreshAllData(false); return; }
        job(google.script.run.withSuccessHandler(next).withFailureHandler(handleServerError));
      };
      next();
    }

    var LOG_LABELS = {
      LOGIN: 'Masuk', CREATE_TENANT: 'Toko didaftarkan', CREATE_TRANSACTION: 'Transaksi', VOID_TRANSACTION: 'Void transaksi', UPDATE_PERMISSIONS: 'Hak akses jabatan', UPDATE_USER_PERMISSIONS: 'Hak akses orang',
      RESET_USER_PERMISSIONS: 'Hak akses orang', BARBER_PAY: 'Ubah gaji', PAYROLL_PAYOUT: 'Catat gaji', PAYROLL_PAID: 'Gaji dibayar', PAYROLL_PROTECTION: 'Proteksi gaji', DELETE_PAYOUT: 'Hapus catatan gaji',
      ADVANCE_CREATE: 'Bon dicatat', ADVANCE_UPDATE: 'Bon diubah', ADVANCE_DELETE: 'Bon dihapus', ADVANCE_REQUEST: 'Bon diajukan', ADVANCE_APPROVE: 'Bon disetujui', ADVANCE_REJECT: 'Bon ditolak',
      ADVANCE_CANCEL: 'Bon dibatalkan', ADVANCE_REPAID: 'Bon dilunasi', ARCHIVE_BARBER: 'Arsip staf', MERGE_CUSTOMERS: 'Gabung pelanggan', BOOKING_DP: 'DP booking', MEMBER_CARD_DESIGN: 'Desain kartu',
      ATTENDANCE_SETTINGS: 'Aturan absensi', ROSTER_SAVE: 'Jadwal bulanan', SAVE_SCHEDULE: 'Jadwal kerja', SAVE_BOOKING_SCHEDULE: 'Jadwal booking', SAVE_SLOT: 'Slot booking', SAVE_SLOT_DAY: 'Slot booking',
      SAVE_QRIS: 'QRIS', SHIFT_OPEN: 'Buka shift', SHIFT_CLOSE: 'Tutup shift', SHIFT_EDIT: 'Ubah shift', SHIFT_DELETE: 'Hapus shift', SHIFT_SETTING: 'Aturan shift'
    };
    function logLabel(a) {
      a = String(a || '');
      return LOG_LABELS[a] || (a.charAt(0) + a.slice(1).toLowerCase()).replace(/_/g, ' ');
    }

    function permListHtml(c, locked) {
      return '<fieldset class="pm-list"' + (locked ? ' disabled' : '') + '><legend class="sr-only">Menu yang bisa dibuka</legend>' + PERM_GROUPS.map(function(g) {
        var items = g[1].filter(function(m) { return ROLE_MODULES[c.role].indexOf(m[0]) !== -1; });
        return items.length ? '<div class="pm-group"><div class="pr-eyebrow">' + g[0] + '</div>' + items.map(function(m) {
          var desc = typeof m[2] === 'string' ? m[2] : (m[2][c.role] || m[2].all);
          return '<label class="pm-row"><input type="checkbox" value="' + m[0] + '"' + (c.mods.indexOf(m[0]) !== -1 ? ' checked' : '') + ' onchange="togglePerm(this.value, this.checked)">' +
            '<span><b>' + escapeHtml(m[1]) + '</b><small>' + escapeHtml(desc) + '</small></span></label>';
        }).join('') + '</div>' : '';
      }).join('') + '</fieldset>';
    }

    function renderPermissionsPage() {
      var tab = PERM_TABS.some(function(t) { return t[0] === APP_STATE.permTab; }) ? APP_STATE.permTab : 'manager';
      APP_STATE.permTab = tab;
      var users = permUsers(), body;
      if (!users.some(function(u) { return u.id === APP_STATE.permUserId; })) APP_STATE.permUserId = users[0] ? users[0].id : '';
      var tools = function(c) {
        return '<div class="pm-tools"><span id="pmCount">' + c.mods.length + ' dari ' + ROLE_MODULES[c.role].length + ' menu</span>' +
          '<button type="button" class="btn btn-secondary btn-sm" onclick="permAll(true)">Pilih semua</button><button type="button" class="btn btn-secondary btn-sm" onclick="permAll(false)">Kosongkan</button></div>';
      };
      var always = function(role) {
        return '<p class="pm-always"><b>Selalu bisa dibuka:</b> Shift Kerja, Absensi, dan Bon ' + (role === 'manager' ? 'miliknya sendiri. Menu Multi Cabang, Hak Akses, dan Pengaturan Toko hanya untuk Owner.' : 'miliknya sendiri, kalau akunnya terdaftar di Data Barber.') + '</p>';
      };
      if (PERM_ROLES[tab]) {
        var c = permCurrent(), special = users.filter(function(u) { return u.role === tab && permUserSaved(u).custom; });
        body = '<div class="card"><h3 class="set-h">Menu untuk ' + PERM_ROLES[tab] + '</h3><p class="set-p">Berlaku untuk semua ' + PERM_ROLES[tab].toLowerCase() +
          (special.length ? ', kecuali yang punya hak khusus: ' + special.map(function(u) { return escapeHtml(u.name); }).join(', ') : '') + '.</p>' + tools(c) + permListHtml(c) + always(tab) + '</div>';
      } else if (tab === 'user') {
        if (!users.length) body = '<div class="card"><p class="set-p" style="margin:0;">Belum ada akun staf. Tambahkan dulu di menu Data Barber.</p></div>';
        else {
          var c2 = permCurrent();
          body = '<div class="card"><h3 class="set-h">Hak khusus untuk satu orang</h3><p class="set-p">Pakai ini kalau ada orang yang menunya harus berbeda dari jabatannya.</p>' +
            '<div class="form-group"><label class="form-label" for="pmUser">Pilih staf</label><select id="pmUser" class="form-control" onchange="APP_STATE.permUserId=this.value;renderPermissionsPage()">' +
              users.map(function(u) { return '<option value="' + escapeHtml(u.id) + '"' + (u.id === c2.user.id ? ' selected' : '') + '>' + escapeHtml(u.name) + ' - ' + PERM_ROLES[u.role] + (String(u.status).toLowerCase() !== 'active' ? ' (nonaktif)' : '') + (permUserSaved(u).custom ? ' - hak khusus' : '') + '</option>'; }).join('') + '</select></div>' +
            '<div class="pm-mode" role="radiogroup" aria-label="Sumber hak akses">' +
              '<label><input type="radio" name="pmMode"' + (c2.custom ? '' : ' checked') + ' onchange="permSetCustom(false)"> Ikut jabatan ' + PERM_ROLES[c2.role] + '</label>' +
              '<label><input type="radio" name="pmMode"' + (c2.custom ? ' checked' : '') + ' onchange="permSetCustom(true)"> Hak khusus</label></div>' +
            (c2.custom ? tools(c2) : '') + permListHtml(c2.custom ? c2 : { role: c2.role, mods: permDraft().role[c2.role] || permSaved(c2.role) }, !c2.custom) + always(c2.role) + '</div>';
        }
      } else {
        body = '<div class="card"><h3 class="set-h">Log Aktivitas</h3><p class="set-p">50 aktivitas terakhir di toko.</p><div class="pm-log">' +
          ((APP_STATE.data.activityLogs || []).map(function(a) {
            var dt = String(a.created_at).replace('T', ' ').slice(0, 16);
            return '<div><div class="pm-log-top"><span class="badge badge-blue">' + escapeHtml(logLabel(a.action)) + '</span><b>' + escapeHtml(getUserName(a.user_id)) + '</b><time>' + escapeHtml(dt) + '</time></div><p>' + escapeHtml(a.details) + '</p></div>';
          }).join('') || '<p class="set-p" style="margin:0;">Belum ada aktivitas tercatat.</p>') + '</div></div>';
      }
      document.getElementById('mainContent').innerHTML = '<div class="set-page pm-page">' +
        '<div class="pr-tabs set-tabs pm-tabs" role="tablist" aria-label="Bagian hak akses">' + PERM_TABS.map(function(t) {
          return '<button type="button" role="tab" id="pmTab-' + t[0] + '" class="' + (t[0] === tab ? 'on' : '') + '" aria-selected="' + (t[0] === tab) + '" onclick="setPermTab(\'' + t[0] + '\')">' + t[1] + '</button>'; }).join('') + '</div>' + body +
        '<div class="pm-foot" id="pmFoot"><span class="set-note" id="pmNote" role="status"></span><button type="button" class="btn btn-secondary hidden" id="pmUndo" onclick="permUndo()">Batalkan</button>' +
          '<button type="button" class="btn btn-primary" id="pmSave" onclick="savePerms()">Simpan Hak Akses</button></div></div>';
      permRefresh();
    }

    function openUserModal(userId) {
      var u = userId ? APP_STATE.data.users.find(function(x) { return x.id === userId; }) : null;
      var html =
        '<h3 style="font-size:1.1rem;font-weight:800;margin-bottom:14px;">' + (u ? 'Edit Akun Pengguna' : 'Tambah Akun Pengguna') + '</h3>' +
        '<form onsubmit="submitUserForm(event, \'' + (u ? u.id : '') + '\')">' +
          '<div class="form-group"><label class="form-label" for="usrName">Nama Lengkap</label><input type="text" id="usrName" class="form-control" value="' + escapeHtml(u ? u.name : '') + '" required></div>' +
          '<div class="form-group"><label class="form-label" for="usrEmail">Email Login</label><input type="email" id="usrEmail" class="form-control" value="' + escapeHtml(u ? u.email : '') + '" required></div>' +
          '<div class="form-group"><label class="form-label" for="usrPass">' + (u ? 'Password Baru (Kosongkan jika tetap)' : 'Password Login') + '</label><input type="password" id="usrPass" class="form-control" placeholder="' + (u ? 'Kosongkan jika tetap' : PASS_RULE_TEXT) + '" ' + (!u ? 'required' : '') + '></div>' +
          '<div class="grid-2">' +
            '<div class="form-group"><label class="form-label" for="usrRole">Jabatan (hak akses)</label>' +
              '<select id="usrRole" class="form-control" required>' +
                (u ? '' : '<option value="">-- Pilih jabatan --</option>') +
                '<option value="owner" ' + (u && u.role === 'owner' ? 'selected' : '') + '>Owner</option>' +
                '<option value="manager" ' + (u && u.role === 'manager' ? 'selected' : '') + '>Manajer</option>' +
                '<option value="admin" ' + (u && u.role === 'admin' ? 'selected' : '') + '>Kasir</option>' +
                '<option value="barber" ' + (u && u.role === 'barber' ? 'selected' : '') + '>Barber</option>' +
              '</select>' +
            '</div>' +
            '<div class="form-group"><label class="form-label" for="usrStatus">Status</label>' +
              '<select id="usrStatus" class="form-control">' +
                '<option value="active" ' + (!u || u.status === 'active' ? 'selected' : '') + '>Aktif</option>' +
                '<option value="inactive" ' + (u && u.status === 'inactive' ? 'selected' : '') + '>Nonaktif</option>' +
              '</select>' +
            '</div>' +
          '</div>' +
          '<div style="display:flex;gap:8px;justify-content:flex-end;margin-top:16px;">' +
            '<button type="button" class="btn btn-secondary" onclick="closeModal()">Batal</button>' +
            '<button type="submit" class="btn btn-primary">Simpan Akun</button>' +
          '</div>' +
        '</form>';
      openModal(html);
    }

    function submitUserForm(event, userId) {
      event.preventDefault();
      var payload = {
        id: userId || '',
        name: document.getElementById('usrName').value,
        email: document.getElementById('usrEmail').value,
        password: document.getElementById('usrPass').value,
        role: document.getElementById('usrRole').value,
        status: document.getElementById('usrStatus').value
      };
      closeModal();
      showLoading('Menyimpan akun...');
      google.script.run
        .withSuccessHandler(function(r) { showToast('success', r.message); refreshAllData(false); })
        .withFailureHandler(handleServerError)
        .saveUserAccount(APP_STATE.authToken, payload);
    }

    function confirmDeleteUser(id) {
      Swal.fire({ title: 'Hapus Akun Pengguna?', icon: 'warning', showCancelButton: true, confirmButtonColor: '#C2412F' }).then(function(res) {
        if (res.isConfirmed) {
          showLoading('Menghapus akun...');
          google.script.run
            .withSuccessHandler(function(r) {
              showToast('success', r.message);
              refreshAllData(false);
            })
            .withFailureHandler(handleServerError)
            .deleteUserAccount(APP_STATE.authToken, id);
        }
      });
    }

    /* --- Unggah logo toko: dikecilkan di perangkat (maks. 256 px, PNG agar transparansi tetap) lalu disimpan sebagai gambar di pengaturan toko --- */
    function logoPreviewRefresh() {
      var box = document.getElementById('logoPrev'), h = document.getElementById('setLogoUrl');
      if (!box || !h) return;
      var src = h.value.trim();
      box.innerHTML = '<img alt="Logo toko" src="' + (src ? escapeHtml(src) : window.getLogoFallbackSvg('icon')) + '" onerror="this.onerror=null;this.src=window.getLogoFallbackSvg(\'icon\')">';
      var rm = document.getElementById('logoRemove'); if (rm) rm.style.display = src ? '' : 'none';
    }
    function logoRemoveBg(cv) {
      var cx = cv.getContext('2d'), w = cv.width, h = cv.height, img = cx.getImageData(0, 0, w, h), d = img.data;
      var corners = [[0, 0], [w - 1, 0], [0, h - 1], [w - 1, h - 1]].map(function(p) { var i = (p[1] * w + p[0]) * 4; return [d[i], d[i + 1], d[i + 2], d[i + 3]]; });
      if (corners.some(function(c) { return c[3] < 200; })) return false; // sudah ada bagian transparan di sudut
      var bg = [0, 1, 2].map(function(k) { return corners.reduce(function(t, c) { return t + c[k]; }, 0) / 4; });
      var near = function(i) { var dr = d[i] - bg[0], dg = d[i + 1] - bg[1], db = d[i + 2] - bg[2]; return dr * dr + dg * dg + db * db <= 55 * 55; };
      var seen = new Uint8Array(w * h), stack = [], x, y;
      var push = function(px, py) { var p = py * w + px; if (!seen[p] && near(p * 4)) { seen[p] = 1; stack.push(p); } };
      for (x = 0; x < w; x++) { push(x, 0); push(x, h - 1); }
      for (y = 0; y < h; y++) { push(0, y); push(w - 1, y); }
      while (stack.length) {
        var p = stack.pop(); d[p * 4 + 3] = 0; x = p % w; y = (p - x) / w;
        if (x > 0) push(x - 1, y); if (x < w - 1) push(x + 1, y); if (y > 0) push(x, y - 1); if (y < h - 1) push(x, y + 1);
      }
      cx.putImageData(img, 0, 0);
      return true;
    }
    function logoProcess(img, removeBg) {
      var iw = img.naturalWidth || img.width || 256, ih = img.naturalHeight || img.height || 256, size = 256, out = '';
      do {
        var k = Math.min(1, size / Math.max(iw, ih)), cv = document.createElement('canvas');
        cv.width = Math.max(1, Math.round(iw * k)); cv.height = Math.max(1, Math.round(ih * k));
        cv.getContext('2d').drawImage(img, 0, 0, cv.width, cv.height);
        if (removeBg) logoRemoveBg(cv);
        out = cv.toDataURL('image/png');
        size = Math.round(size * 0.75);
      } while (out.length > 150000 && size >= 64);
      return out.length > 150000 ? '' : out;
    }
    function logoApply() {
      var o = APP_STATE.logoOrig, h = document.getElementById('setLogoUrl');
      if (!o || !h) return;
      var rm = document.getElementById('logoRmBg'), url = logoProcess(o, !!(rm && rm.checked));
      if (!url) { showToast('error', 'Gambar terlalu rumit untuk dijadikan logo. Gunakan gambar yang lebih sederhana.'); return; }
      h.value = url; var l = document.getElementById('setLogoLink'); if (l) l.value = '';
      logoPreviewRefresh(); drawReceiptPreview(); markSettingsDirty('identity');
    }
    function onLogoPicked(input) {
      var file = input.files && input.files[0];
      if (!file) return;
      if (!/^image\//.test(file.type)) { showToast('warning', 'File harus berupa gambar (PNG atau JPG).'); input.value = ''; return; }
      if (file.size > 8 * 1024 * 1024) { showToast('warning', 'Ukuran file maksimal 8 MB.'); input.value = ''; return; }
      var img = new Image(), url = URL.createObjectURL(file);
      img.onload = function() { URL.revokeObjectURL(url); APP_STATE.logoOrig = img; logoApply(); showToast('success', 'Logo siap. Ketuk Simpan untuk memakainya.'); };
      img.onerror = function() { URL.revokeObjectURL(url); showToast('error', 'File gambar tidak bisa dibaca.'); };
      img.src = url; input.value = '';
    }
    function onLogoLink(v) { var h = document.getElementById('setLogoUrl'); if (h) { h.value = String(v || '').trim(); APP_STATE.logoOrig = null; logoPreviewRefresh(); drawReceiptPreview(); } }
    function clearLogo() {
      var h = document.getElementById('setLogoUrl'), l = document.getElementById('setLogoLink');
      if (h) h.value = ''; if (l) l.value = ''; APP_STATE.logoOrig = null; logoPreviewRefresh(); drawReceiptPreview(); markSettingsDirty('identity');
    }

    /* --- Desain Kartu Member (Pengaturan Toko) --- */
    function memberCardDesignHtml(foot) {
      var c = memberCardConfig();
      var opt = function(v, cur, label) { return '<option value="' + v + '"' + (v === cur ? ' selected' : '') + '>' + label + '</option>'; };
      return '<div class="card" id="cardDesign">' +
        '<h3 class="set-h">Desain Kartu Member</h3><p class="set-p">Berlaku untuk kartu yang dibuat setelah disimpan. Kartu lama tetap bisa di-scan.</p>' +
        '<div class="set-cols"><div class="set-view">' +
        '<canvas id="cardPrev" class="card-prev" width="1011" height="638" role="img" aria-label="Pratinjau kartu member"></canvas></div><div>' +
        '<div class="form-group"><div class="form-label">Warna kartu</div><div class="card-colors">' +
          CARD_COLORS.map(function(x) { return '<button type="button" title="' + x[0] + '" aria-label="' + x[0] + '" data-c="' + x[1] + '" style="background:' + x[1] + ';" onclick="setCardColor(\'' + x[1] + '\')"></button>'; }).join('') +
          '<label class="btn btn-secondary btn-sm" style="cursor:pointer;margin:0;">Warna lain <input type="color" id="cdColor" value="' + c.color + '" oninput="setCardColor(this.value)"></label></div></div>' +
        '<div class="form-group"><div class="form-label">Gambar latar (opsional)</div>' +
          '<div style="display:flex;gap:8px;flex-wrap:wrap;">' +
            '<label class="btn btn-secondary btn-sm" style="cursor:pointer;margin:0;"><i data-lucide="upload" style="width:14px;height:14px;"></i> Unggah Gambar<input type="file" id="cdFile" accept="image/*" style="display:none;" onchange="onCardBgPicked(this)"></label>' +
            '<button type="button" class="btn btn-secondary btn-sm" id="cdBgRemove" onclick="clearCardBg()">Hapus Gambar</button></div>' +
          '<div class="att-hint">Terbaik 1011 x 638 piksel. Nama dan QR ditambahkan otomatis, jadi tidak perlu ada di gambar.</div></div>' +
        '<div class="grid-2">' +
          '<div class="form-group"><label class="form-label" for="cdText">Warna tulisan</label><select id="cdText" class="form-control" onchange="cardPreview()">' + opt('auto', c.text, 'Otomatis') + opt('light', c.text, 'Putih') + opt('dark', c.text, 'Gelap') + '</select></div>' +
          '<div class="form-group" id="cdShadeBox"><label class="form-label" for="cdShade">Lapisan di atas gambar</label><select id="cdShade" class="form-control" onchange="cardPreview()">' + opt('0', c.shade, 'Tanpa lapisan') + opt('35', c.shade, 'Tipis (disarankan)') + opt('60', c.shade, 'Tebal') + '</select><div class="att-hint">Membuat tulisan lebih jelas.</div></div>' +
        '</div>' +
        '<div class="form-group"><label class="form-label" for="cdTitle">Judul kartu</label><input type="text" id="cdTitle" class="form-control" maxlength="24" placeholder="KARTU MEMBER" value="' + escapeHtml(c.title) + '" oninput="cardPreview()"></div>' +
        '<div class="form-group"><label class="form-label" for="cdNote">Tulisan bawah (opsional)</label><input type="text" id="cdNote" class="form-control" maxlength="60" placeholder="Contoh: IG @tokoanda atau alamat toko" value="' + escapeHtml(c.note) + '" oninput="cardPreview()"></div>' +
        '</div></div>' + foot('card', '<button type="button" class="btn btn-primary" onclick="saveCardDesign()">Simpan Desain Kartu</button>' +
          '<button type="button" class="btn btn-secondary" onclick="resetCardDesign()">Kembalikan ke Bawaan</button>') +
      '</div>';
    }
    function cardDesignInit(draft) {
      if (!document.getElementById('cardPrev')) return;
      if (draft) { APP_STATE.cardDraft = draft; cardPreview(); return; }
      var c = memberCardConfig(), d = APP_STATE.cardDraft = { bg: '', changed: false, loading: !!c.bg_id };
      cardPreview();
      if (!c.bg_id) return;
      memberCardBg(c.bg_id).then(function(src) { if (APP_STATE.cardDraft === d && !d.changed) { d.bg = src; d.loading = false; cardPreview(); } })
        .catch(function() { d.loading = false; showToast('warning', 'Gambar latar kartu tidak bisa dimuat.'); });
    }
    function readCardDesign() {
      var v = function(id) { return document.getElementById(id).value; };
      return { color: v('cdColor').toUpperCase(), title: v('cdTitle').trim(), note: v('cdNote').trim(), text: v('cdText'), shade: v('cdShade') };
    }
    function cardPreview() {
      var cv = document.getElementById('cardPrev'), d = APP_STATE.cardDraft;
      if (!cv || !d) return;
      var cfg = readCardDesign(), has = !!d.bg || (d.loading && !d.changed);
      document.querySelectorAll('.card-colors [data-c]').forEach(function(b) { b.classList.toggle('on', !has && b.getAttribute('data-c') === cfg.color); });
      document.getElementById('cdShadeBox').style.display = has ? '' : 'none';
      document.getElementById('cdBgRemove').style.display = has ? '' : 'none';
      drawMemberCard({ id: 'CST-000123', name: 'Nama Pelanggan', created_at: new Date().toISOString() }, cv, { cfg: cfg, bg: d.bg }).catch(function() {});
    }
    function setCardColor(v) {
      document.getElementById('cdColor').value = v; markSettingsDirty('card');
      if (APP_STATE.cardDraft && APP_STATE.cardDraft.bg) showToast('info', 'Warna terlihat setelah gambar latar dihapus.');
      cardPreview();
    }
    function setCardBg(src) { var d = APP_STATE.cardDraft; d.bg = src; d.changed = true; d.loading = false; markSettingsDirty('card'); cardPreview(); }
    function clearCardBg() { setCardBg(''); }
    function resetCardDesign() {
      var set = function(id, v) { document.getElementById(id).value = v; };
      set('cdColor', '#1D4FCB'); set('cdTitle', ''); set('cdNote', ''); set('cdText', 'auto'); set('cdShade', '35');
      clearCardBg(); showToast('info', 'Ketuk Simpan Desain Kartu untuk memakainya.');
    }
    // dipotong ke ukuran kartu dan dikompres di perangkat
    function cardBgProcess(img) {
      var cv = document.createElement('canvas'), W = cv.width = 1011, H = cv.height = 638, cx = cv.getContext('2d');
      var k = Math.max(W / img.naturalWidth, H / img.naturalHeight), w = img.naturalWidth * k, h = img.naturalHeight * k, out = '', q = 0.88;
      cx.fillStyle = '#fff'; cx.fillRect(0, 0, W, H); cx.imageSmoothingQuality = 'high'; cx.drawImage(img, (W - w) / 2, (H - h) / 2, w, h);
      do { out = cv.toDataURL('image/jpeg', q); q -= 0.12; } while (out.length > 260000 && q > 0.2);
      return out.length > 400000 ? '' : out;
    }
    function onCardBgPicked(input) {
      var file = input.files && input.files[0];
      if (!file) return;
      if (!/^image\//.test(file.type)) { showToast('warning', 'File harus berupa gambar (JPG atau PNG).'); input.value = ''; return; }
      if (file.size > 15 * 1024 * 1024) { showToast('warning', 'Ukuran file maksimal 15 MB.'); input.value = ''; return; }
      var img = new Image(), url = URL.createObjectURL(file);
      img.onload = function() {
        var out = img.naturalWidth ? cardBgProcess(img) : ''; URL.revokeObjectURL(url);
        if (!out) { showToast('error', 'Gambar tidak bisa dipakai. Coba gambar lain.'); return; }
        setCardBg(out);
        showToast(img.naturalWidth < 800 ? 'warning' : 'success', img.naturalWidth < 800 ? 'Gambar kecil, hasilnya bisa buram. Ketuk Simpan jika tetap dipakai.' : 'Gambar siap. Ketuk Simpan Desain Kartu.');
      };
      img.onerror = function() { URL.revokeObjectURL(url); showToast('error', 'File gambar tidak bisa dibaca.'); };
      img.src = url; input.value = '';
    }
    function saveCardDesign() {
      var d = APP_STATE.cardDraft, bg = d.changed ? d.bg : null;
      showLoading('Menyimpan desain kartu...');
      google.script.run
        .withSuccessHandler(function(r) {
          if (bg !== null) APP_STATE.cardBgCache = { id: r.config.bg_id, src: bg };
          APP_STATE.data.settings.member_card = JSON.stringify(r.config);
          hideLoading(); d.changed = false; markSettingsDirty('card', false); cardPreview();
          showToast('success', r.message);
        })
        .withFailureHandler(handleServerError)
        .saveMemberCard(APP_STATE.authToken, readCardDesign(), bg);
    }

    function readShopSettingsForm() {
      var v = function(id) { var el = document.getElementById(id); return el ? el.value : ''; };
      var c = function(id) { var el = document.getElementById(id); return el && el.checked ? '1' : '0'; };
      return {
        shop_name: v('setShopName'),
        shop_address: v('setShopAddr'),
        shop_phone: v('setShopPhone'),
        logo_url: v('setLogoUrl').trim(),
        receipt_header: v('setHeader').trim(),
        receipt_footer: v('setFooter'),
        receipt_paper: v('setPaper') === '58' ? '58' : '80',
        receipt_show_logo: c('setShowLogo'),
        receipt_show_cashier: c('setShowCashier'),
        receipt_show_points: document.getElementById('setShowPoints') ? c('setShowPoints') : ((APP_STATE.data.settings || {}).receipt_show_points === '0' ? '0' : '1')
      };
    }
    function drawReceiptPreview() {
      var box = document.getElementById('rcPreview');
      if (!box) return;
      var f = readShopSettingsForm();
      var D = APP_STATE.data;
      var trx = (D.transactions || []).filter(function(t) { return t.status === 'paid'; }).slice(-1)[0];
      var items = trx ? (D.transactionItems || []).filter(function(i) { return i.transaction_id === trx.id; }) : [];
      if (!trx || !items.length) {
        var srv = (D.services || [])[0] || { name: 'Haircut', price: 50000 };
        var brb = (D.barbers || []).find(function(b) { return b.staff_role !== 'cashier'; });
        trx = { invoice_no: 'INV-CONTOH-0001', customer_id: '', cashier_id: (APP_STATE.currentUser || {}).id, created_at: (D.serverDate || '') + ' 10:30',
                subtotal: srv.price, discount_total: 0, total: srv.price, payment_method: 'Tunai', cash_received: 100000, change_amount: 100000 - srv.price, status: 'paid' };
        items = [{ item_name: srv.name, qty: 1, unit_price: srv.price, subtotal: srv.price, barber_id: brb ? brb.id : '' }];
      }
      if (trx.points_balance == null) trx = Object.assign({}, trx, { points_earned: 50, points_redeemed: 0, points_balance: 120 }); // contoh poin
      var saved = D.settings;
      D.settings = Object.assign({}, saved || {}, f);
      try {
        box.innerHTML = buildReceiptHtml(trx, items, { paper: f.receipt_paper, showLogo: f.receipt_show_logo === '1', showCashier: f.receipt_show_cashier === '1', showPoints: f.receipt_show_points === '1', header: f.receipt_header, footer: f.receipt_footer });
      } finally { D.settings = saved; }
    }

    // Cek token yang tersimpan di localStorage saat halaman dimuat agar tetap masuk otomatis
    document.addEventListener('DOMContentLoaded', function() {
      startUpdateChecks();
      if (typeof applyBrandLogos === 'function') applyBrandLogos();
      if (typeof lucide !== 'undefined') lucide.createIcons();
      restoreSession();
    });

    // Dijalankan setelah seluruh app.js dimuat: menu butuh ROLE_MODULES dan pengaturan lain di file ini.
    function restoreSession() {
      var user = null, token = null;
      try {
        token = window.localStorage.getItem('barbersync_token');
        user = JSON.parse(window.localStorage.getItem('barbersync_user') || 'null');
      } catch (e) {}
      if (token && user && user.id) onLoginSuccess(user, token);
    }
