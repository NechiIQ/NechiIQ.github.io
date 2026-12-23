# NechiIQ community chat setup

The site uses Supabase Auth, Postgres, and Realtime for chat. Its in-app search uses a Supabase Edge Function with Brave Search for ranked links and OpenAI for a concise answer based on those sources. The Supabase project URL and public publishable key are configured in `index.html`; provider API keys remain server-side.

1. Run [`supabase-chat.sql`](supabase-chat.sql) in your project's Supabase SQL Editor. If you already ran an earlier version, run this updated script again; it adds GitHub profile-name handling and the search rate-limit table/function.
2. Create a GitHub OAuth App in **GitHub → Settings → Developer settings → OAuth Apps → New OAuth App**:
   - **Application name:** `NechiIQ Browser`
   - **Homepage URL:** `https://nechiiq.github.io/`
   - **Authorization callback URL:** `https://dnzgxnvewqvjnfutigeo.supabase.co/auth/v1/callback`
3. In Supabase, open **Authentication → Providers → GitHub**, enable the provider, and enter the OAuth App's **Client ID** and **Client secret**. Save the secret in Supabase only; never put it in `index.html`.
4. In Supabase **Authentication → URL Configuration**, set **Site URL** to `https://nechiiq.github.io` and add `https://nechiiq.github.io/` to the allowed redirect URLs. The app is served directly from the site root; GitHub OAuth returns to that same root URL. Use exact URLs, not wildcards.
5. Create or sign into your account in the chat, then bootstrap the first admin from the SQL Editor by replacing the email below with the email on that Supabase account:

   ```sql
   insert into public.chat_admins (user_id)
   select id from auth.users where lower(email) = lower('you@example.com')
   on conflict (user_id) do nothing;
   ```

6. Get API keys from Brave Search and OpenAI. From the repository root, install/use the Supabase CLI, then set the keys as Edge Function secrets and deploy the function:

   ```sh
   supabase secrets set --project-ref dnzgxnvewqvjnfutigeo BRAVE_SEARCH_API_KEY=your_brave_key OPENAI_API_KEY=your_openai_key
   supabase functions deploy search-web --project-ref dnzgxnvewqvjnfutigeo
   ```

   The project's `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are provided to Edge Functions by Supabase. Never place the service-role key, Brave key, or OpenAI key in the website or commit them to GitHub.

After the first admin is seeded, signed-in admins can approve or reject admin requests from the chat panel. Users cannot grant themselves admin privileges; the role table has no client insert policy or grant. The SQL trigger filters a basic set of common English curse words before messages are stored, and RLS restricts message deletion and request review to admins.

The browser SDK is loaded from jsDelivr; chat and search require a network connection to Supabase and that CDN. Search terms are sent to Brave Search, and returned result titles/snippets are sent to OpenAI to generate the answer; do not use it for sensitive private searches. If search is not deployed or its provider secrets are missing, search reports an error instead of opening a third-party results page. Search is limited to 10 requests per client IP per minute. The configured browser key is a public publishable key; never replace it with a `service_role` or secret key.

GitHub sign-in is enabled in the site UI but will not work until the GitHub OAuth App and Supabase GitHub provider are configured as above. If you previously made an admin using email/password, a GitHub OAuth login may create a different Supabase user; bootstrap or approve the GitHub account separately if that happens.
