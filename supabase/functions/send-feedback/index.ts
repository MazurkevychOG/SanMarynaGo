const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405, headers: corsHeaders });

  try {
    const { message, page, attachment } = await req.json();
    const clean = typeof message === "string" ? message.trim() : "";
    if (!clean || clean.length > 4000) {
      return Response.json({ error: "Message must contain 1–4000 characters." }, { status: 400, headers: corsHeaders });
    }

    let safeAttachment: { filename: string; contentType: string; content: string } | null = null;
    if (attachment != null) {
      const filename = typeof attachment.filename === "string" ? attachment.filename.replace(/[\\/\\r\\n]/g, "_").slice(0, 180) : "";
      const contentType = typeof attachment.contentType === "string" ? attachment.contentType.slice(0, 120) : "application/octet-stream";
      const content = typeof attachment.content === "string" ? attachment.content : "";
      if (!filename || !content || !/^[A-Za-z0-9+/]*={0,2}$/.test(content) || content.length > 7_000_000) {
        return Response.json({ error: "Invalid attachment. Maximum file size is 5 MB." }, { status: 400, headers: corsHeaders });
      }
      const padding = content.endsWith("==") ? 2 : content.endsWith("=") ? 1 : 0;
      const byteLength = Math.floor(content.length * 3 / 4) - padding;
      if (byteLength > 5 * 1024 * 1024) {
        return Response.json({ error: "Attachment is larger than 5 MB." }, { status: 413, headers: corsHeaders });
      }
      safeAttachment = { filename, contentType, content };
    }

    const safePage = typeof page === "string" ? page.slice(0, 500) : "Not provided";
    const emailApiKey = Deno.env.get("RESEND_API_KEY");
    const telegramToken = Deno.env.get("TELEGRAM_BOT_TOKEN");
    const telegramChatId = Deno.env.get("TELEGRAM_CHAT_ID");

    let emailSent = false;
    let telegramSent = false;

    if (emailApiKey) {
      try {
        const emailPayload: Record<string, unknown> = {
          from: "SanMarynaGO Contact <onboarding@resend.dev>",
          to: ["mazurkevich.alexandr1977@gmail.com"],
          subject: "SanMarynaGO — new contact message",
          text: `New message from SanMarynaGO:\n\n${clean}\n\nPage: ${safePage}`,
        };
        if (safeAttachment) {
          emailPayload.attachments = [{
            filename: safeAttachment.filename,
            content: safeAttachment.content,
          }];
        }
        const emailResponse = await fetch("https://api.resend.com/emails", {
          method: "POST",
          headers: { "Authorization": `Bearer ${emailApiKey}`, "Content-Type": "application/json" },
          body: JSON.stringify(emailPayload),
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

    if (telegramToken && telegramChatId) {
      try {
        if (safeAttachment) {
          const bytes = Uint8Array.from(atob(safeAttachment.content), c => c.charCodeAt(0));
          const form = new FormData();
          form.append("chat_id", telegramChatId);
          form.append("document", new Blob([bytes], { type: safeAttachment.contentType }), safeAttachment.filename);
          form.append("caption", "SanMarynaGO — new contact attachment");
          const docResponse = await fetch(`https://api.telegram.org/bot${telegramToken}/sendDocument`, { method: "POST", body: form });
          const docResult = await docResponse.json().catch(() => ({}));
          if (docResponse.ok && docResult?.ok === true) {
            const textResponse = await fetch(`https://api.telegram.org/bot${telegramToken}/sendMessage`, {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ chat_id: telegramChatId, text: `SanMarynaGO — нове повідомлення\n\n${clean}\n\nСторінка: ${safePage}` }),
            });
            const textResult = await textResponse.json().catch(() => ({}));
            telegramSent = textResponse.ok && textResult?.ok === true;
            if (!telegramSent) console.error("Telegram message error:", textResult);
          } else {
            console.error("Telegram document error:", docResult);
          }
        } else {
          const telegramResponse = await fetch(`https://api.telegram.org/bot${telegramToken}/sendMessage`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
              chat_id: telegramChatId,
              text: `SanMarynaGO — нове повідомлення\n\n${clean}\n\nСторінка: ${safePage}`,
            }),
          });
          const telegramResult = await telegramResponse.json().catch(() => ({}));
          telegramSent = telegramResponse.ok && telegramResult?.ok === true;
          if (!telegramSent) console.error("Telegram API error:", telegramResult);
        }
      } catch (error) {
        console.error("Telegram request failed:", error);
      }
    } else {
      console.error("Telegram secrets are not fully configured.");
    }

    if (!emailSent && !telegramSent) {
      return Response.json({ error: "Message could not be delivered. Check email and Telegram configuration." }, { status: 502, headers: corsHeaders });
    }

    return Response.json({ ok: true, emailSent, telegramSent, attachmentIncluded: !!safeAttachment }, { headers: corsHeaders });
  } catch (error) {
    console.error("send-feedback failed:", error);
    return Response.json({ error: "Invalid request." }, { status: 400, headers: corsHeaders });
  }
});
