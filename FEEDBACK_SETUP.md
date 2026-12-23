# Feedback email setup

The Settings > Feedback button calls the Supabase Edge Function `send-feedback`.
The function sends messages to **mazurkevych.og@gmail.com** using Resend.

## One-time activation (without installing programs)

1. Create an account at https://resend.com, create an API key, and verify the recipient address if Resend requests it.
2. In Supabase Dashboard, open **Edge Functions** and choose **Deploy a new function** / **Via Editor**.
3. Name the function `send-feedback`, paste the contents of `supabase/functions/send-feedback/index.ts`, and deploy it. If the dashboard offers a **Verify JWT** option, turn it off for this function (the site also allows anonymous visitors to send feedback).
4. In Supabase Dashboard, open **Edge Function Secrets** and add:
   - Name: `RESEND_API_KEY`
   - Value: the API key created in Resend.

The sender is Resend's test sender `onboarding@resend.dev`. Resend's account restrictions apply; if it requires a verified sending domain, configure one in Resend and update the `from` field in the function before deployment.

Until the function is deployed and the secret is set, the Feedback button will report that sending is unavailable. No email credentials are stored in the website.
