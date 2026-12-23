const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405, headers: corsHeaders });

  try {
    const { message, page } = await req.json();
    const clean = typeof message === "string" ? message.trim() : "";
    if (!clean || clean.length > 4000) {
      return Response.json({ error: "Message must contain 1–4000 characters." }, { status: 400, headers: corsHeaders });
    }

    const apiKey = Deno.env.get("RESEND_API_KEY");
    if (!apiKey) return Response.json({ error: "Email service is not configured." }, { status: 503, headers: corsHeaders });

    const safePage = typeof page === "string" ? page.slice(0, 500) : "Not provided";
    const response = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Authorization": `Bearer ${apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: "SanMarynaGO Feedback <onboarding@resend.dev>",
        to: ["mazurkevich.alexandr1977@gmail.com"],
        subject: "SanMarynaGO — new feedback",
        text: `New feedback from SanMarynaGO:\n\n${clean}\n\nPage: ${safePage}`,
      }),
    });
    const result = await response.json().catch(() => ({}));
    if (!response.ok) {
      console.error("Resend API error:", result);
      return Response.json({ error: "Email provider rejected the message." }, { status: 502, headers: corsHeaders });
    }
    return Response.json({ ok: true }, { headers: corsHeaders });
  } catch (error) {
    console.error("send-feedback failed:", error);
    return Response.json({ error: "Invalid request." }, { status: 400, headers: corsHeaders });
  }
});