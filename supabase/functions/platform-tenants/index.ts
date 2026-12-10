// Supabase Edge Function: platform-tenants
// Mengelola toko (tenant) BarberSync. HANYA untuk pengelola platform: akun yang terdaftar di
// tabel platform_admins (diisi manual lewat SQL Editor). Pengguna toko biasa ditolak 403.
//
// Aksi (POST JSON):
//   { action: "whoami" }   -> { platform_admin: true|false } (boleh untuk semua akun yang masuk;
//                             dipakai aplikasi untuk memutuskan apakah menu Kelola Toko tampil)
//   { action: "list" }
//   { action: "create", slug, name, phone?, address?, branch_name?,
//     owner_name, owner_email, owner_password }
//   { action: "set_status", tenant_id, status: "active" | "suspended" }
//   { action: "set_plan", tenant_id, plan, plan_until?, is_trial?, extra_branches?, extra_staff?,
//     discount_pct?, plan_note? }   -> paket & masa aktif toko (platform_set_tenant_plan)
//   { action: "set_announcement", text, level?: "info" | "warning", until?: "YYYY-MM-DD" }
//     -> pengumuman untuk semua toko (platform_set_announcement); text kosong = hapus
//
// "create" membuat akun login Owner (Auth Admin API) lalu memanggil platform_create_tenant,
// yang membuat toko dan isi awalnya dalam satu transaksi. Bila langkah kedua gagal, akun login
// yang baru dibuat dihapus lagi.
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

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
    const { data: pa } = await admin.from("platform_admins").select("user_id").eq("user_id", user.id).maybeSingle();
    const body = await req.json();
    if (body.action === "whoami") return json({ success: true, platform_admin: !!pa });
    if (!pa) throw new HttpError(403, "Akses ditolak: khusus pengelola platform BarberSync.");

    const rpc = async (fn: string, args: Record<string, unknown>) => {
      const { data, error } = await admin.rpc(fn, args);
      if (error) throw new HttpError(400, error.message);
      return data;
    };

    if (body.action === "list") {
      return json({
        success: true,
        tenants: await rpc("platform_list_tenants", {}),
        plans: await rpc("platform_list_plans", {}),
        announcement: await rpc("public_announcement", {}),
      });
    }

    if (body.action === "set_status") {
      return json(await rpc("platform_set_tenant_status", {
        p_tenant_id: String(body.tenant_id ?? ""), p_status: String(body.status ?? ""),
      }));
    }

    if (body.action === "set_plan") {
      return json(await rpc("platform_set_tenant_plan", {
        payload: {
          tenant_id: String(body.tenant_id ?? ""), plan: String(body.plan ?? ""),
          plan_until: body.plan_until ?? "", is_trial: !!body.is_trial,
          extra_branches: body.extra_branches ?? 0, extra_staff: body.extra_staff ?? 0,
          discount_pct: body.discount_pct ?? 0, plan_note: String(body.plan_note ?? ""),
        },
      }));
    }

    if (body.action === "set_announcement") {
      return json(await rpc("platform_set_announcement", {
        payload: {
          text: String(body.text ?? ""), level: String(body.level ?? "info"), until: String(body.until ?? ""),
        },
      }));
    }

    if (body.action === "create") {
      const email = String(body.owner_email ?? "").trim().toLowerCase();
      const password = String(body.owner_password ?? "").trim();
      const ownerName = String(body.owner_name ?? "").trim();
      const slug = String(body.slug ?? "").trim().toLowerCase();
      const name = String(body.name ?? "").trim();
      if (!slug || !name) throw new HttpError(400, "Alamat dan nama toko wajib diisi.");
      if (!ownerName || !email) throw new HttpError(400, "Nama dan email Owner wajib diisi.");
      if (password.length < 8) throw new HttpError(400, "Password Owner minimal 8 karakter.");
      if (!(/[A-Za-z]/.test(password) && /[0-9]/.test(password))) {
        throw new HttpError(400, "Password Owner harus berisi huruf dan angka.");
      }

      // Cek alamat toko lebih dulu agar tidak membuat akun login yang langsung dihapus lagi.
      const { data: used } = await admin.from("tenants").select("id").eq("slug", slug).maybeSingle();
      if (used) throw new HttpError(400, `Alamat toko "${slug}" sudah dipakai toko lain.`);

      const { data: created, error: cerr } = await admin.auth.admin.createUser({ email, password, email_confirm: true });
      if (cerr || !created?.user) {
        const m = cerr?.message ?? "Gagal membuat akun.";
        throw new HttpError(400, /already|registered|exists/i.test(m) ? `Email "${email}" sudah digunakan oleh akun lain.` : m);
      }
      try {
        const res = await rpc("platform_create_tenant", {
          payload: {
            slug, name, owner_id: created.user.id, owner_name: ownerName, owner_email: email,
            phone: body.phone ?? "", address: body.address ?? "", branch_name: body.branch_name ?? "",
          },
        });
        return json(res);
      } catch (e) {
        await admin.auth.admin.deleteUser(created.user.id);
        throw e;
      }
    }

    throw new HttpError(400, "Aksi tidak dikenali.");
  } catch (e) {
    if (e instanceof HttpError) return json({ error: e.message }, e.status);
    return json({ error: (e as Error).message ?? "Terjadi kesalahan sistem." }, 500);
  }
});
