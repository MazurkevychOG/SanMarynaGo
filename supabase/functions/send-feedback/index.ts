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

    const safePage = typeof page === "string" ? page.slice(0, 500) : "Not provided";
    const emailApiKey = Deno.env.get("RESEND_API_KEY");
    const telegramToken = Deno.env.get("TELEGRAM_BOT_TOKEN");
    const telegramChatId = Deno.env.get("TELEGRAM_CHAT_ID");

    let emailSent = false;
    let telegramSent = false;

    // Email delivery remains enabled independently of Telegram.
    if (emailApiKey) {
      try {
        const emailResponse = await fetch("https://api.resend.com/emails", {
          method: "POST",
          headers: { "Authorization": `Bearer ${emailApiKey}`, "Content-Type": "application/json" },
          body: JSON.stringify({
            from: "SanMarynaGO Feedback <onboarding@resend.dev>",
            to: ["mazurkevich.alexandr1977@gmail.com"],
            subject: "SanMarynaGO — new feedback",
            text: `New feedback from SanMarynaGO:\n\n${clean}\n\nPage: ${safePage}`,
          }),
        });
        const emailResult = await emailResponse.json().catch(() => ({}));
        emailSent = emailResponse.ok;
        if (!emailSent) console.error("Resend API error:", emailResult);
      } catch (error) {
        console.error("Resend request failed:", error);
      }
    } else {
      console.error("RESEND_API_KEY is not configured.");
    }

    // Telegram delivery is additional; its failure does not prevent email delivery.
    if (telegramToken && telegramChatId) {
      try {
        const telegramResponse = await fetch(`https://api.telegram.org/bot${telegramToken}/sendMessage`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            chat_id: telegramChatId,
            text: `SanMarynaGO — новий відгук\n\n${clean}\n\nСторінка: ${safePage}`,
          }),
        });
        const telegramResult = await telegramResponse.json().catch(() => ({}));
        telegramSent = telegramResponse.ok && telegramResult?.ok === true;
        if (!telegramSent) console.error("Telegram API error:", telegramResult);
      } catch (error) {
        console.error("Telegram request failed:", error);
      }
    } else {
      console.error("Telegram secrets are not fully configured.");
    }

    if (!emailSent && !telegramSent) {
      return Response.json({ error: "Feedback could not be delivered. Check email and Telegram configuration." }, { status: 502, headers: corsHeaders });
    }

    return Response.json({ ok: true, emailSent, telegramSent }, { headers: corsHeaders });
  } catch (error) {
    console.error("send-feedback failed:", error);
    return Response.json({ error: "Invalid request." }, { status: 400, headers: corsHeaders });
  }
});
