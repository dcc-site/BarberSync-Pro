// Supabase Edge Function: admin-users
// Membuat / mengubah / menghapus akun login (Supabase Auth) + profil role.
// Hanya bisa dipanggil oleh pengguna login dengan role owner atau manager.
// Multi-tenant: fungsi ini memakai service_role (melewati RLS), jadi batas toko ditegakkan
// di sini. Akun baru masuk toko (tenant) pemanggil, dan akun dari toko lain diperlakukan
// sebagai "tidak ditemukan" untuk ubah maupun hapus.
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

const ROLES = ["owner", "manager", "admin", "barber"];
const MANAGER_ALLOWED = ["admin", "barber"];

class HttpError extends Error {
  constructor(public status: number, message: string) { super(message); }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
    const svc = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

    const userClient = createClient(url, anon, {
      global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
    });
    const { data: { user } } = await userClient.auth.getUser();
    if (!user) throw new HttpError(401, "Sesi berakhir, silakan masuk lagi");

    const admin = createClient(url, svc, { auth: { persistSession: false } });
    const { data: me } = await admin.from("profiles").select("role,status,tenant_id").eq("id", user.id).maybeSingle();
    if (!me || String(me.status).toLowerCase() !== "active") throw new HttpError(403, "Akun tidak aktif atau tidak valid.");
    const { data: tenant } = await admin.from("tenants").select("status").eq("id", me.tenant_id).maybeSingle();
    if (!tenant || tenant.status !== "active") {
      throw new HttpError(403, "Akses toko ini sedang dinonaktifkan. Hubungi pengelola BarberSync.");
    }
    if (!["owner", "manager"].includes(me.role)) throw new HttpError(403, "Akses ditolak: Anda tidak memiliki izin untuk aksi ini.");
    const isOwner = me.role === "owner";
    const tenantId: string = me.tenant_id;

    // Manager mengelola akun lewat menu Data Barber, jadi perlu izin modul itu (aturan sama dengan has_module di database).
    if (!isOwner) {
      const own = await admin.from("user_permissions").select("allowed_modules").eq("user_id", user.id).eq("tenant_id", tenantId).maybeSingle();
      const row = own.data ? own : await admin.from("permissions").select("allowed_modules").eq("tenant_id", tenantId).eq("role", me.role).maybeSingle();
      if (own.error || row.error) throw new HttpError(500, "Hak akses tidak dapat diperiksa. Silakan coba lagi.");
      const mods = String(row.data ? row.data.allowed_modules : "all").split(",");
      if (mods[0] !== "all" && !mods.includes("barbers")) throw new HttpError(403, "Akses ditolak: izin Data Barber tidak diberikan untuk akun Anda.");
    }

    // Profil target hanya dianggap ada bila satu toko dengan pemanggil.
    const findTarget = async (id: string) => {
      const { data } = await admin.from("profiles").select("role").eq("id", id).eq("tenant_id", tenantId).maybeSingle();
      return data;
    };

    const body = await req.json();

    if (body.action === "upsert_user") {
      const id: string | undefined = body.id || undefined;
      const name = String(body.name ?? "").trim();
      const email = body.email ? String(body.email).trim().toLowerCase() : "";
      const password = body.password ? String(body.password).trim() : "";
      const role = String(body.role ?? "");
      const status = body.status ? String(body.status) : "";

      if (!name || !ROLES.includes(role)) throw new HttpError(400, "Nama dan Role pengguna wajib diisi dengan benar.");
      if (!isOwner && !MANAGER_ALLOWED.includes(role)) throw new HttpError(403, "Manager hanya boleh mengelola akun Kasir dan Barber.");
      if (password && password.length < 8) throw new HttpError(400, "Password minimal 8 karakter.");
      if (password && !(/[A-Za-z]/.test(password) && /[0-9]/.test(password))) {
        throw new HttpError(400, "Password harus berisi huruf dan angka.");
      }

      if (!id) {
        if (!email) throw new HttpError(400, "Email wajib diisi.");
        if (!password) throw new HttpError(400, "Password untuk akun baru wajib diisi (minimal 8 karakter, huruf dan angka).");
        const { data: created, error: cerr } = await admin.auth.admin.createUser({
          email, password, email_confirm: true,
        });
        if (cerr || !created?.user) {
          const m = cerr?.message ?? "Gagal membuat akun.";
          throw new HttpError(400, /already|registered|exists/i.test(m) ? `Email "${email}" sudah digunakan oleh akun lain.` : m);
        }
        const { error: perr } = await admin.from("profiles").insert({
          id: created.user.id, name, email, role, status: status || "active", tenant_id: tenantId,
        });
        if (perr) {
          await admin.auth.admin.deleteUser(created.user.id);
          throw new HttpError(400, perr.message);
        }
        return json({ success: true, id: created.user.id, message: "Akun pengguna baru berhasil dibuat." });
      }

      // Update akun yang sudah ada
      const target = await findTarget(id);
      if (!target) throw new HttpError(404, "Akun pengguna tidak ditemukan.");
      if (!isOwner && !MANAGER_ALLOWED.includes(target.role)) {
        throw new HttpError(403, "Manager tidak boleh mengubah akun Owner atau Manager.");
      }
      const authUpd: Record<string, unknown> = {};
      if (email) authUpd.email = email;
      if (password) authUpd.password = password;
      if (Object.keys(authUpd).length) {
        const { error: uerr } = await admin.auth.admin.updateUserById(id, authUpd);
        if (uerr) {
          const m = uerr.message;
          throw new HttpError(400, /already|registered|exists/i.test(m) ? `Email "${email}" sudah digunakan oleh akun lain.` : m);
        }
      }
      const prof: Record<string, unknown> = { name, role };
      if (email) prof.email = email;
      if (status) prof.status = status;
      const { error: perr } = await admin.from("profiles").update(prof).eq("id", id).eq("tenant_id", tenantId);
      if (perr) throw new HttpError(400, perr.message);
      return json({ success: true, id, message: "Data akun pengguna diperbarui." });
    }

    if (body.action === "delete_user") {
      if (!isOwner) throw new HttpError(403, "Hanya Owner yang dapat menghapus akun.");
      const id = String(body.id ?? "");
      if (!id) throw new HttpError(400, "ID akun wajib diisi.");
      if (id === user.id) throw new HttpError(400, "Anda tidak dapat menghapus akun Anda sendiri yang sedang login.");
      if (!(await findTarget(id))) throw new HttpError(404, "Akun pengguna tidak ditemukan.");
      const { error: derr } = await admin.auth.admin.deleteUser(id);
      if (derr) throw new HttpError(400, derr.message);
      return json({ success: true, message: "Akun pengguna berhasil dihapus." });
    }

    throw new HttpError(400, "Aksi tidak dikenali.");
  } catch (e) {
    if (e instanceof HttpError) return json({ error: e.message }, e.status);
    return json({ error: (e as Error).message ?? "Terjadi kesalahan sistem." }, 500);
  }
});
