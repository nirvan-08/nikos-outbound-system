// Team accounts for the dashboard. Admin only (checked with the caller's own
// session against outbound.is_admin()). Creating a user needs the service
// role, which stays here and never reaches the browser.
//
// Actions (POST JSON):
//   {action: "create", name, username, password}   -> new employee login
//   {action: "set_password", user_id, password}
//   {action: "set_active", user_id, active}         -> switch an employee's login off/on
//   {action: "rename", user_id, name}
//
// It only ever creates employees; the admin role is never handed out here.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const DOMAIN = Deno.env.get("LOGIN_EMAIL_DOMAIN") ?? "nikos-outbound.local";
const USERNAME = /^[a-z0-9._-]{3,32}$/;
const UUID = /^[0-9a-f-]{36}$/i;
// Long enough to make "switched off" permanent in practice (about 100 years).
const BANNED = "876000h";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json(405, { code: "bad_request", message: "POST only" });

  const url = Deno.env.get("SUPABASE_URL")!;
  const asCaller = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
    db: { schema: "outbound" },
  });
  const { data: u } = await asCaller.auth.getUser();
  if (!u?.user) return json(401, { code: "not_allowed", message: "Sign in first." });
  const { data: admin } = await asCaller.rpc("is_admin");
  if (admin !== true) return json(403, { code: "not_allowed", message: "Only the admin can manage the team." });

  const svc = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    db: { schema: "outbound" },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  let p: Record<string, unknown>;
  try { p = await req.json(); } catch { return json(400, { code: "bad_request", message: "Invalid JSON" }); }
  const action = String(p.action ?? "");
  const name = String(p.name ?? "").trim();
  const password = String(p.password ?? "");
  const userId = String(p.user_id ?? "");

  const target = async () => {
    if (!UUID.test(userId)) return null;
    const { data } = await svc.from("team_members").select("*").eq("user_id", userId).maybeSingle();
    return data;
  };

  if (action === "create") {
    const username = String(p.username ?? "").trim().toLowerCase();
    if (!name || name.length > 60) return json(400, { code: "bad_request", message: "Give a name of up to 60 characters." });
    if (!USERNAME.test(username)) {
      return json(400, { code: "bad_username", message: "Usernames are 3 to 32 lowercase letters, numbers, dots, dashes or underscores." });
    }
    if (password.length < 8) return json(400, { code: "weak_password", message: "Use a password of at least 8 characters." });

    const { data: taken } = await svc.from("team_members").select("user_id").eq("username", username).maybeSingle();
    if (taken) return json(409, { code: "username_taken", message: "That username is already used." });

    const { data: created, error } = await svc.auth.admin.createUser({
      email: `${username}@${DOMAIN}`,
      password,
      email_confirm: true,
      user_metadata: { name },
    });
    if (error || !created?.user) {
      if (/already|registered|exists/i.test(error?.message ?? "")) {
        return json(409, { code: "username_taken", message: "That username is already used." });
      }
      if (/password/i.test(error?.message ?? "")) return json(400, { code: "weak_password", message: error!.message });
      return json(502, { code: "create_failed", message: error?.message ?? "Couldn't create the login." });
    }

    const member = { user_id: created.user.id, name, username, role: "employee", active: true };
    const { error: insErr } = await svc.from("team_members").insert(member);
    if (insErr) {
      await svc.auth.admin.deleteUser(created.user.id);
      return json(502, { code: "create_failed", message: insErr.message });
    }
    return json(200, { ok: true, member });
  }

  if (action === "set_password") {
    const m = await target();
    if (!m) return json(404, { code: "not_found", message: "No such team member." });
    if (password.length < 8) return json(400, { code: "weak_password", message: "Use a password of at least 8 characters." });
    const { error } = await svc.auth.admin.updateUserById(m.user_id, { password });
    if (error) return json(502, { code: "update_failed", message: error.message });
    return json(200, { ok: true });
  }

  if (action === "set_active") {
    const m = await target();
    if (!m) return json(404, { code: "not_found", message: "No such team member." });
    if (m.role !== "employee") return json(400, { code: "bad_request", message: "The admin login can't be switched off here." });
    const active = p.active === true;
    // Banning stops sign-in and refreshes; the inactive flag stops data access at once.
    const { error } = await svc.auth.admin.updateUserById(m.user_id, { ban_duration: active ? "none" : BANNED });
    if (error) return json(502, { code: "update_failed", message: error.message });
    const { error: upErr } = await svc.from("team_members").update({ active }).eq("user_id", m.user_id);
    if (upErr) return json(502, { code: "update_failed", message: upErr.message });
    return json(200, { ok: true });
  }

  if (action === "rename") {
    const m = await target();
    if (!m) return json(404, { code: "not_found", message: "No such team member." });
    if (!name || name.length > 60) return json(400, { code: "bad_request", message: "Give a name of up to 60 characters." });
    const { error } = await svc.from("team_members").update({ name }).eq("user_id", m.user_id);
    if (error) return json(502, { code: "update_failed", message: error.message });
    return json(200, { ok: true });
  }

  return json(400, { code: "bad_request", message: "Unknown action." });
});
