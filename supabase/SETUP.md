# Supabase setup for Rally Lab (JCVC)

This is a one-time setup, about 15 minutes. It creates the free online
database that will hold the JCVC roster, every match and the season stats.
Nothing in the app uses it yet; the app starts using it in the next phases.

Supabase's menus get renamed now and then. If a label below doesn't match
exactly, look for the closest one.

## 1. Create the project
1. Go to supabase.com and sign in (the same account as SK Bite Advisor is
   fine).
2. Click **New project**.
   - **Name:** `rally-lab`
   - **Database password:** let it generate one and save it in your password
     manager. You won't need it for the app. **Never** share it or paste it
     into chat or the repo.
   - **Region:** Canada (Central) if it's offered, otherwise the closest US
     region.
   - **Plan:** Free. The free plan allows two active projects, so Bite Advisor
     and Rally Lab together use both.
   - **Data access:** keep **Enable Data API** on, leave **Grant API access to
     new tables automatically** off, and turn **Enable RLS on new tables
     automatically** on.
   - Skip **Connect GitHub**.
3. Wait a minute or two while it sets up.

## 2. Create the tables and security rules
1. In Supabase, open **SQL Editor** → **New query**.
2. Paste the **entire** contents of `supabase/schema.sql` and click **Run**.
3. Supabase may warn about "destructive operations". That's expected: the
   script removes old copies of its own security rules before recreating
   them, and never deletes tables or data. Click **Run query**.
4. You should see "Success. No rows returned". Running it again later is
   safe: it won't duplicate anything.

This creates the **2027** season (January 1 to December 31) and one
sign-in called **Organizer**: that's you. You rename it in the app.

## 3. Turn on anonymous sign-in
The app signs your phone in quietly, with no email or phone number, and then
asks for your PIN (Settings → Organizer sign-in). Nobody else needs to sign in.
1. Open **Authentication** → **Sign In / Providers** (sometimes just
   **Providers**).
2. Turn on **Allow anonymous sign-ins** and save.

## 4. Send me the two public values
Open **Project Settings** → **API** (or **API Keys**) and copy:
- the **Project URL** (looks like `https://abcdefgh.supabase.co`)
- the **publishable** key (older projects call it the **anon public** key)

These two are designed to be public. The security rules from step 2 are
what protect the data. **Do not** copy the `service_role` / **secret** key.
That one must never leave the Supabase dashboard.

## 5. When the sign-in phase goes live
Open the app → **Settings** → **Organizer sign-in** → choose your 4-digit
PIN. Do this right away, before you share the app, so nobody else can claim
it. Then rename yourself, add the JCVC roster, and tap **Share app** to send
parents the link (they don't need a PIN: they can only view).

**Forgot your PIN?** In Supabase open **SQL Editor** and run:

```sql
update public.scorers set pin_hash = null, failed_attempts = 0, locked_until = null where is_organizer;
delete from public.scorer_devices;
```

Then choose a new PIN in the app. Your matches and roster are untouched.

## How the protection works (plain language)
- **Anyone with the app** can see the roster, every match and the season
  stats, without signing in. The app is a public web page, so treat
  everything in it as public: use first names and last initials for players.
- **Only you, the organizer** (signed in with your PIN), can send matches
  to the cloud, edit the roster, start a new season and delete matches.
  With one uploader there's never a question of whose copy wins.
- Anyone else can still score a match on their own phone; it just stays on
  that phone.
- The app can't write to the tables directly: every change goes through
  checked functions in the database, and the database enforces these rules,
  not just the app.
- PINs are stored scrambled (bcrypt hash) and can't be read back by anyone.
  5 wrong PINs lock sign-in for 15 minutes. A phone that's already signed
  in stays signed in, so sign in once before the season starts.
- A match arriving late from a phone that was offline never overwrites a
  newer copy: each copy carries a version number that only goes up.
- Accepted limits: someone could choose the organizer PIN before you do if
  you wait (reset it with the SQL above), and a very patient person could
  keep guessing PINs at 5 tries per 15 minutes.

## Free plan notes
- Free projects pause after about a week without "activity", and a plain
  read doesn't always count (Supabase sent a pause warning in January 2027
  while a read every 3 days was working). So two pingers call
  `keep_awake()` every day. It writes one timestamp to its own one-row
  `heartbeat` table and can't change anything else. If the project pauses
  anyway, open the Supabase dashboard and click **Restore**. Data is kept.
- **After updating the repo, run `supabase/schema.sql` again** (SQL Editor →
  New query → paste the whole file → Run) so the database has
  `keep_awake()`. It's safe to run again. Until then the GitHub pinger falls
  back to a read and shows a warning.
- **First pinger: GitHub.** `.github/workflows/supabase-keepalive.yml` runs
  every day. If it fails, GitHub emails you. GitHub switches scheduled
  jobs off after 60 days without changes to the repo; to turn it back on,
  open the repo's **Actions** tab → **Supabase keep-awake** → **Enable
  workflow**. **Run workflow** there tests it any time.
- **Second pinger: cron-job.org.** A free cron-job.org job makes the same
  request once a day. It doesn't depend on GitHub, so Supabase stays awake
  even if the GitHub job gets switched off. To set it up:
  1. Sign in at cron-job.org (the same account as Bite Advisor is fine) →
     **Create cronjob**.
  2. Tap **Import from cURL** and paste:
     ```bash
     curl -X POST "https://yuxfycdfhebalyklsoqg.supabase.co/rest/v1/rpc/keep_awake" -H "apikey: sb_publishable_uKRNXZN9HCnTVPafyzD2ug_qXt-vd3l" -H "Content-Type: application/json" -d '{}'
     ```
  3. **Common** tab: give it a title (e.g. "RALLY LAB") and set the
     schedule to **Every day** at a morning time. The import can reset the
     schedule, so check it.
  4. **Advanced** tab: check method **POST**, the headers `apikey` (ends in
     `…qXt-vd3l`) and `Content-Type: application/json`, and the request
     body `{}`. Set your time zone.
  5. **Notifications** tab: turn on emails when the job fails and when it's
     disabled (cron-job.org switches off a job that keeps failing).
  6. **Test run** should show **200 OK** and `{"ok": true, "beat_at": …}`.
     (A 404 means `schema.sql` hasn't been run since this update.) Then
     **Create**.

  Only ever use the public `sb_publishable_…` key here, never the secret /
  service_role key or the database password. If either pinger emails a
  failure, open the Supabase dashboard; if the project is paused, click
  **Restore**.
- At tournaments many phones share the same gym Wi-Fi. Anonymous sign-ins
  are limited per hour per internet address; if the app can't connect there, check **Authentication** → **Rate Limits**.

## Re-running the security tests (for developers)
The tests in `supabase/tests/` run against a local PostgreSQL database,
never against Supabase:

```bash
createdb vbtest
psql -d vbtest -f supabase/tests/local-supabase-stub.sql -f supabase/schema.sql
psql -d vbtest -f supabase/tests/security-tests.sql
```

Each check prints PASS or FAIL, and the last line counts them. Every check
must pass.
