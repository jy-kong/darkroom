# Darkroom

A ChatGPT-style AI chat, image and video studio in a single web page.

- **Models:** Pollinations (gen.pollinations.ai). Free mode works without a key; add a Pollinations key in Settings for every model, including video.
- **Sign-in and sync:** Google sign-in through Supabase. Chats, images, videos, saved prompts and settings sync across devices; share links make a read-only copy anyone can open.
- **Storage:** IndexedDB in the browser first, then the `darkroom` Supabase project (Postgres tables with row level security, and two storage buckets).
- **Hosting:** GitHub Pages serves `index.html`. There is no server to run.

## Files

| File | What it is |
|---|---|
| `index.html` | The whole app. The Supabase project URL and publishable key at the top of its script are public by design. |
| `darkroom-supabase.sql` | Tables, privacy rules, functions and storage buckets for cloud sync. Run once in Supabase's SQL Editor; safe to run again. |

## Settings at the top of `index.html`

```js
const CLOUD_URL = '…';      // Supabase Project URL
const CLOUD_KEY = '…';      // Supabase publishable key (sb_publishable_…), never the secret key
const POLLI_APP_KEY = '';   // Pollinations publishable app key (pk_…): turns on Connect with Pollinations and developer earnings
```

## Keeping the free Supabase project awake

`.github/workflows/keepalive.yml` asks the database one tiny question every Monday and Thursday, so the Free project doesn't pause after a quiet week. GitHub turns scheduled workflows off in a public repository after 60 days without a commit; re-enable it under Actions if that happens. Delete the file if you don't want it.

Never put a Supabase secret key or a Pollinations secret key (`sk_…`) in this file. Everything in this repository is public.
