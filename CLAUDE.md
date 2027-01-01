# Rally Lab: notes for working on this repo

Volleyball scoring and stats app for one club team, **JCVC**. Season 2027
starts in January.

## Ground rules
- **Single file:** the app is `index.html` (HTML, CSS, JS). No build step, no
  framework, no package.json. Keep it that way. Loading a pinned client
  library from a CDN `<script>` tag (with an integrity hash) is fine.
- **Hosting:** GitHub Pages from `main`; merging to `main` deploys the app
  live. **Never push straight to `main`.** Every change goes on a branch and
  gets a pull request; the owner reviews, tests and merges it.
  Keep one logical change per pull request.
- **Phones first:** used courtside on a phone, often with poor gym signal.
  Recording must never wait on the network.
- **Data on the phone (until the cloud phases ship):** localStorage keys
  `vb-dashboard-data` (current match, roster, lineup, settings) and
  `vb-saved-rosters`, plus `vb-match-history` (finished matches, kept when a
  new match starts; feeds the Season view on the Players screen until the
  cloud season stats replace it), `vb-cloud-roster` (last team roster read
  from the cloud), `vb-cloud-season` (small per-match summaries of the
  current season, by version, for the Season tab), `vb-cloud-me` (signed-in
  organizer, for no-signal use)
  and `rl-cloud-session-v1` (Supabase session, written by the library).
  Keep old data loading: earlier event types (`stuff`,
  `hands-on`, `success`, `receive-error`, `dt-error`, `net-touch`,
  `net-error`) still count in the stats.
- Best of 3: sets 1–2 to 25, set 3 to 15, win by 2.

## Cloud backend (Supabase, approved plan, built in phases)
1. Database: `supabase/schema.sql`, tests in `supabase/tests/`, owner's
   guide `supabase/SETUP.md`.
2. Organizer sign-in (4-digit PIN hidden in Settings, Supabase anonymous
   sign-in), "Share app" link with Add to Home Screen steps (viewers need no
   PIN), organizer tools, JCVC roster in the cloud and cached on the phone.
   **Shipped.** Settings → Team. The team roster replaces the phone roster
   (`applyCloudRoster`); a phone player with the same jersey number becomes
   that team player (ids remapped in the current match); other phone players
   stay as "this phone" guests. Viewers never create a Supabase session; only
   the organizer's sign-in does. Only a 401/403 answer signs a phone out.
3. Guided match setup (opponent/event → who's here → lineup → first serve and
   setter), matches saved on the phone first then uploaded with `save_match`
   (version numbers only go up), live read-only viewing, "Counts toward
   season" switch.
   **3a shipped:** `+ New match` opens the setup (`newMatch` → `renderSetup`
   → `setupNext` → `startNewMatch`); `meta` holds `eventName`, `matchDate`,
   `countsForSeason`, `present`. `saveState()` bumps `meta.version` for any
   match with play (never sample data); `meta.cloudId` belongs to
   `meta.matchId` (`ensureCloudIdentity`). The organizer's phone uploads the
   current match and pending Saved matches with `flushUploads()` (2 s after a
   change, on `online`, after sign-in, retry every 30 s); `uploadedVersion`
   marks what the cloud has. Status in the top bar (`#syncPill`).
   **3b shipped:** live read-only viewing. The organizer's top bar shows a
   share button (`#liveLinkBtn`) once the current match is uploaded; it
   shares `?match=<cloudId>`. Opening that link (or the "Live now" banner on
   the Live screen, `refreshLiveList`, live matches updated in the last 3 h)
   shows the Watch page (`openWatch`, `#watchView`): score, server, momentum,
   recent points, team and player stats, and Report. `pollWatch` asks only
   for `version` every 10 s and downloads the match when it goes up; no
   Supabase change was needed (anyone can already read `matches`).
4. Season stats tab and past matches; season CSV.
   **Shipped:** a sixth bottom tab, Season (`#view-season`, `renderSeason`):
   record, team stats per set, season leaders (hitting needs 20 attempts,
   pass 10 passes), the match list (tap → Watch page) and `exportSeasonCSV`.
   `refreshSeason` lists the season's matches and downloads only new or
   changed ones (5 at a time), keeping `matchSummary` totals in
   `vb-cloud-season`. Scrimmages are listed but not counted. The Players
   tab's Season scope uses the same cloud data (`seasonEntries`), and falls
   back to `vb-match-history` until the season has loaded once. The app
   still opens on Live for everyone (owner's choice).
5. Keep-awake jobs like SK Bite Advisor.
   **Shipped:** `.github/workflows/supabase-keepalive.yml` and a
   cron-job.org job (owner sets it up, steps in `supabase/SETUP.md`), both
   daily. Reads alone didn't stop a pause warning (Jan 2027), so both call
   `keep_awake()` with the publishable key: the one write anyone may make. It
   only stamps `heartbeat.beat_at` (one row, at most every 10 minutes); keep
   it that narrow. The workflow falls back to a read if the function is
   missing. Older matches saved on the phone (all from before 2027)
   stay on the phone and are not uploaded (owner's choice); matches without
   a `cloudId` never upload.
   **Deleting a match:** the organizer's Watch page has a trash button
   (`deleteWatchedMatch` → `admin_delete_match`, with a confirm). A copy on
   the phone (current match or Saved matches) gets `noUpload` so it never
   uploads again; the sync pill then says "On this phone only".

Access model: **anyone with the app can read** seasons, players and
matches (signed out). **Only the organizer writes** (matches, roster,
seasons, deletes), and only through the database functions; the tables have
no direct write grants. Other phones can score locally but never upload.

## Match reports
- **Summary image:** `openReport(src)` from Stats ("Share report")
  or a Saved matches row. `paintSummary` draws a 1080×1350
  portrait card, dark theme (`reportTheme('dark')`). Shared with
  `navigator.share({files})`, download fallback. Files are rendered when the
  modal opens so the tap keeps the phone's share gesture.
- **PDF** (Letter, light theme, 4 pages: summary, set by set, players,
  rotations and errors). jsPDF 4.2.1 loads from jsDelivr with an integrity
  hash only when a report opens (`loadJsPdf`); without signal the image still
  works and the PDF button says "PDF needs signal the first time".
- The momentum chart painter `paintMomentum` is shared by the Stats screen,
  the image and the PDF.
- **Starting lineups:** `setStarters(view, n)` reads the lineup of a set's
  first rally (`rotationAtRally`); `paintStarters` draws it as a small court
  (net at top, P4 P3 P2 / P5 P6 P1, P1 outlined, S = setter). The image shows
  jersey numbers under each set's momentum chart; PDF page 2 shows numbers
  and names beside each set. Sets with no lineup say "Not recorded".

## Security rules
- **Never commit secret or admin keys** (the Supabase secret / service_role
  key, database password). The Project URL and publishable key are public by
  design and may be committed.
- Supabase anonymous sign-ins get the `authenticated` role. Never grant a
  write just for being `authenticated`: always require `i_am_organizer()`.
- After any change to `supabase/schema.sql`, run the local tests (see
  `supabase/SETUP.md`): every line must say PASS. The schema must stay safe
  to run twice.
- Never test sign-in against the owner's real project: use a simulated
  Supabase in the browser test (real supabase-js, fake responses).
- The Project URL and publishable key are in `index.html` (public by design).
  The library loads from jsDelivr, pinned with an integrity hash, `async`;
  the app must keep working when it can't load.
