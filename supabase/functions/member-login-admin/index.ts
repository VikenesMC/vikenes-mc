import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Cache-Control": "no-store",
  "Content-Type": "application/json",
};
function respond(body: object, status = 200) {
  return new Response(JSON.stringify(body), { status, headers });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers });
  if (req.method !== "POST") return respond({ error: "bad_method" }, 405);

  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false, autoRefreshToken: false } });
  const bearer = req.headers.get("Authorization")?.match(/^Bearer (.+)$/i)?.[1];
  if (!bearer) return respond({ error: "not_allowed" }, 401);

  const { data: identity } = await db.auth.getUser(bearer);
  if (!identity.user) return respond({ error: "not_allowed" }, 401);
  const { data: president } = await db.from("members").select("id")
    .eq("id", identity.user.id).eq("status", "approved").eq("role", "President").maybeSingle();
  if (!president) return respond({ error: "not_allowed" }, 403);

  const input = await req.json().catch(() => null);
  if (!input || typeof input.member_id !== "string" || !/^[0-9a-f-]{36}$/i.test(input.member_id)) {
    return respond({ error: "bad_member" }, 400);
  }
  const { data: target } = await db.from("members").select("id").eq("id", input.member_id)
    .eq("status", "approved").maybeSingle();
  if (!target) return respond({ error: "not_found" }, 404);
  const { data: account, error: lookupError } = await db.auth.admin.getUserById(target.id);
  if (lookupError || !account.user?.email) return respond({ error: "not_found" }, 404);

  if (input.action === "email") {
    const email = typeof input.email === "string" ? input.email.trim().toLowerCase() : "";
    if (email.length > 254 || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
      return respond({ error: "bad_email" }, 400);
    }
    const { error } = await db.auth.admin.updateUserById(target.id, { email, email_confirm: true });
    if (error) {
      return ["email_exists", "user_already_exists"].includes(error.code ?? "")
        ? respond({ error: "email_exists" }, 409)
        : respond({ error: "email_update_failed" }, 502);
    }
    return respond({ saved: true });
  }

  if (input.action === "recovery") {
    const { data, error } = await db.auth.admin.generateLink({ type: "recovery", email: account.user.email });
    if (error || !data.properties?.hashed_token || data.user?.id !== target.id) {
      return respond({ error: "recovery_failed" }, 502);
    }
    return respond({ token_hash: data.properties.hashed_token });
  }
  return respond({ error: "bad_action" }, 400);
});
