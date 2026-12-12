# CONVORA — easy website publishing (no terminal / no Wrangler)

This package is a static website/PWA starter. GitHub Pages can host the front-end without Netlify credits, Wrangler, Node.js, or command-line deployment.

## Important before publishing
- GitHub Pages on GitHub Free requires a **public repository**. The website and all files in that repository are publicly viewable. Do not upload passwords, Supabase service-role keys, WhatsApp/Meta tokens, payment secrets, customer exports, or private data.
- The Supabase URL and browser-safe anon/publishable key are intended for browser use, but Supabase Row Level Security (RLS) must be correctly configured. Never use a service-role key in this site.
- This is not yet a complete commercial WhatsApp SaaS. Live WhatsApp sending, AI replies, payment checkout, subscription enforcement, and production operations still need backend implementation and provider credentials.

## Part A — create the GitHub repository
1. Sign in at https://github.com/ (create a free account if needed).
2. Open https://github.com/new
3. Repository name: `convora`
4. Choose **Public** (required for GitHub Free Pages).
5. Turn on **Add a README file**, then click **Create repository**.

## Part B — upload these website files in your browser
1. Open the new `convora` repository.
2. Click **Add file** → **Upload files**.
3. On your computer, extract this ZIP first.
4. Open the extracted `convora` folder. Select its contents (not the outer folder) and drag them into GitHub's upload area. Make sure `index.html` appears at the repository root alongside `assets`, `manifest.webmanifest`, and `sw.js`.
5. Scroll down and click **Commit changes**.

## Part C — turn on GitHub Pages
1. In the repository, click **Settings** → **Pages**.
2. Under **Build and deployment**, choose **Deploy from a branch**.
3. Select branch **main** and folder **/(root)**.
4. Click **Save**.
5. Wait for the Pages deployment to finish. Return to Settings → Pages and open **Visit site**. The address will look like `https://YOUR-GITHUB-USERNAME.github.io/convora/`.

## Part D — configure Supabase after the site is live
1. Open your published CONVORA site → Settings & API.
2. Enter your Supabase project URL and the browser-safe anon/publishable key.
3. Click **Save connection settings**, then **Test connection**.
4. Sign in and create your workspace. If the test fails, use the exact error shown in CONVORA; do not rerun SQL scripts blindly.

## Current product limits
This package includes the CONVORA front-end, PWA assets, Supabase integration starter, SQL scripts, and a WhatsApp webhook starter. Hosting the website does not itself activate WhatsApp sending, AI, billing, or production security. Those require deployed server-side functions, provider approvals/secrets, testing, and policy pages.
