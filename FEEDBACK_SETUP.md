# Feedback email setup

The Settings > Feedback button calls the Supabase Edge Function `send-feedback`.
The function sends messages to **mazurkevych.og@gmail.com** using Resend.

## One-time activation

1. Create a free account at https://resend.com and verify the recipient address if Resend requests it.
2. In Supabase Dashboard, open Project Settings / Edge Functions / Secrets and add:
   - Name: `RESEND_API_KEY`
   - Value: the API key created in Resend.
3. Deploy the function from the Supabase CLI in the repository root:
   ```sh
   supabase functions deploy send-feedback --no-verify-jwt
   ```
   The function source is `supabase/functions/send-feedback/index.ts`.

The sender is Resend's test sender `onboarding@resend.dev`. Resend's account restrictions apply; if it requires a verified sending domain, configure one in Resend and update the `from` field in the function before deployment.

Until the function is deployed and the secret is set, the Feedback button will report that sending is unavailable. No email credentials are stored in the website.
