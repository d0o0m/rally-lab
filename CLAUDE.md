# Rally Lab: notes for working on this repo

Volleyball scoring and stats app for one club team, **JCVC**. Season 2027
starts in January.

## Ground rules
- **Single file:** the app is `index.html` (HTML, CSS, JS). No build step, no
  framework, no package.json. Keep it that way. Loading a pinned client
  library from a CDN `<script>` tag (with an integrity hash) is fine.
- **Hosting:** GitHub Pages from `main`. Work on a branch; merge only when the
  owner says so.
- **Phones first:** used courtside on a phone, often with poor gym signal.
  Recording must never wait on the network.
- **Data on the phone (until the cloud phases ship):** localStorage keys
  `vb-dashboard-data` (current match, roster, lineup, settings) and
  `vb-saved-rosters`. Keep old data loading: earlier event types (`stuff`,
  `hands-on`, `success`, `receive-error`, `dt-error`, `net-touch`,
  `net-error`) still count in the stats.
- Best of 3: sets 1–2 to 25, set 3 to 15, win by 2.
- **Player names: first name + last initial** (e.g. "Maya R."), because
  anyone with the app can see the roster and stats. The roster editor
  shortens full names automatically ("Maya Rodriguez" → "Maya R."), and
  moving the existing phone roster to the cloud does the same.

## Cloud backend (Supabase, approved plan, built in phases)
1. Database: `supabase/schema.sql`, tests in `supabase/tests/`, owner's
   guide `supabase/SETUP.md`.
2. Scorekeeper sign-in (name + 4-digit PIN, Supabase anonymous sign-in),
   invites (share sheet with `?invite=<scorer id>` link, like SK Bite
   Advisor), organizer tools, JCVC roster in the cloud and cached on the phone.
3. Guided match setup (opponent/event → who's here → lineup → first serve and
   setter), matches saved on the phone first then uploaded with `save_match`
   (version numbers only go up), live read-only viewing, "Counts toward
   season" switch, "Send to season" for matches scored while signed out.
4. Season stats tab and past matches; season CSV.
5. Move existing phone data to the cloud; keep-awake jobs (GitHub workflow +
   cron-job.org) like SK Bite Advisor.

Access model: **anyone with the app can read** seasons, players and
matches (signed out). Only signed-in scorekeepers write, and only through the
database functions; the tables have no direct write grants. Only the
organizer manages scorekeepers, the roster, seasons and match deletion.

## Security rules
- **Never commit secret or admin keys** (the Supabase secret / service_role
  key, database password). The Project URL and publishable key are public by
  design and may be committed.
- Supabase anonymous sign-ins get the `authenticated` role. Never grant a
  write just for being `authenticated`: always require `my_scorer_id()` or
  `i_am_organizer()`.
- After any change to `supabase/schema.sql`, run the local tests (see
  `supabase/SETUP.md`): every line must say PASS. The schema must stay safe
  to run twice.
- Never test sign-in against the owner's real project with real names.
