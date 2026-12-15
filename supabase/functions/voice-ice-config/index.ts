import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const stunServers = [
  { urls: "stun:stun.l.google.com:19302" },
  { urls: "stun:stun.cloudflare.com:3478" },
];

function base64UrlToText(value: string): string {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized + "=".repeat((4 - normalized.length % 4) % 4);
  return atob(padded);
}

async function createTurnCredential(username: string, secret: string): Promise<string> {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-1" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, encoder.encode(username));
  return btoa(String.fromCharCode(...new Uint8Array(signature)));
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "Method not allowed" }), {
      status: 405,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }

  try {
    // Supabase's gateway validates this JWT because verify_jwt is enabled for this function.
    const bearer = req.headers.get("Authorization") || "";
    const token = bearer.replace(/^Bearer\s+/i, "");
    const tokenPayload = token.split(".")[1];
    if (!tokenPayload) {
      return new Response(JSON.stringify({ error: "Authentication required" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const claims = JSON.parse(base64UrlToText(tokenPayload));
    const userId = typeof claims.sub === "string" ? claims.sub : "";
    if (!userId) {
      return new Response(JSON.stringify({ error: "Invalid session" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const urls = (Deno.env.get("VOICE_TURN_URLS") || "")
      .split(",")
      .map((url) => url.trim())
      .filter((url) => url.startsWith("turn:") || url.startsWith("turns:"));
    const sharedSecret = Deno.env.get("VOICE_TURN_SHARED_SECRET") || "";
    let iceServers: Array<Record<string, unknown>> = [...stunServers];
    let turnConfigured = false;

    if (urls.length && sharedSecret) {
      const expiresAt = Math.floor(Date.now() / 1000) + 3600;
      const username = expiresAt + ":" + userId;
      const credential = await createTurnCredential(username, sharedSecret);
      iceServers = [...iceServers, { urls, username, credential }];
      turnConfigured = true;
    }

    return new Response(JSON.stringify({
      iceServers,
      turnConfigured,
      credentialTtlSeconds: turnConfigured ? 3600 : 0,
    }), {
      status: 200,
      headers: { ...corsHeaders, "Content-Type": "application/json", "Cache-Control": "no-store" },
    });
  } catch (_error) {
    return new Response(JSON.stringify({ error: "Unable to prepare voice call network configuration" }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
