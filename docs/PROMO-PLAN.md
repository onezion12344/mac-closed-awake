# Promo film series — 2026-12-05

A plan for one master film + modular feature films, built from **OpenMotion
(Open Design) templates** that are small HTML packages — no desktop install and
no large dependency tree.

## The short answer

- **Master brand film:** **V091 — Notion, “Any tool. Any agent. / the backbone
  of your dock”**. It is a Dock with surrounding apps changing while one core
  icon stays put, then everything else disappears and only the brand remains.
  That is almost a bespoke template for a Mac utility whose sheep lives in the
  Dock.
- **Feature films:** **V150 — Cognition, “A desktop tool shown through focused
  actions”** (Devin Desktop). Start on the full window, push into one area,
  fix a caption underneath, show one action and one result. It already has
  sections for a session tree, terminal, rule settings — the app has Workload,
  Freeze, Core rules and Focus.
- **Social / changelog cuts:** **V260 — Cursor, “Agent feature update
  cadence”**. One sentence on black, then one short interaction on white. A
  perfect rhythm for 6–10s vertical clips.

These are references with a video, motion notes, and an editable `motion.md`
package. They are **245–513 KB ZIPs** containing `preview.html`, demo scenes,
`style.json`, `timeline.json`, `tracks.json` and reference frames. Open
`preview.html` in a browser; no OpenDesign install required.

## Template links

| Code | Template | Why it fits | Page |
|---|---|---|---|
| **V091** | Notion — Any tool. Any agent. | Dock, invariant icon, changing surroundings, ends on the brand | https://open-design.ai/templates/notion-any-tool-any-agent-motion-design/ |
| **V150** | A desktop tool shown through focused actions | Full window → focused area, fixed captions, one action/result | https://open-design.ai/templates/a-desktop-tool-shown-through-focused-actions-motion-design/ |
| **V260** | Cursor — Agent feature update cadence | Sentence on black + short interaction on white; social rhythm | https://open-design.ai/templates/agent-feature-update-cadence-motion-design/ |
| **V301** | A product launch connected by blue light | 75s launch narrative; glass symbols; adapt blue to gold/ice | https://open-design.ai/templates/a-product-launch-connected-by-blue-light-motion-design/ |
| **V204** | Resend — INBOXES | 11.6s dark teaser; giant heading + backlight | https://open-design.ai/templates/resend-inboxes-motion-design/ |

The V091/V150/V260 `motion.md` packages can be downloaded from their pages
(“motion.md”). The packages include the editable HTML choreography; the
reference JPGs are brand material and should **not** be committed to this repo.

## Disk reality

- Data volume: **8.4 GB free, 99% used**. Enough for the HTML packages and a
  series of MP4s; not enough for an Electron install plus node_modules plus
  render caches.
- **Do not install OpenDesign/OpenMotion for this.** The template ZIPs are
  under 1 MB together; `preview.html` runs in the browser. Render by screen
  recording the browser, or on the existing OpenMotion/HyperFrames render host
  used for the 48-second film.
- If the full OpenDesign editor is wanted later, free 10–20 GB first (the app’s
  Disk tab or a manual cleanup); not now.
- The current film is 12.9 MB (`landing/product-video.mp4`); a 20–30s master
  and six 12–20s features should stay well under 1 GB.

## One production system, many cuts

Do not make unrelated films. Build **one visual system** and cut it three ways:

1. **Master — 20–30s, 16:9.** The story. Landing hero, GitHub release, Product
   Hunt.
2. **Feature chapters — 12–20s each, 16:9.** One per feature; can stand alone
   and can be stitched into the master. Feature sections, YouTube, X.
3. **Vertical cuts — 6–10s, 9:16.** One hook + one interaction. Shorts, Reels,
   TikTok, Bilibili.

The master uses three seconds from each chapter; the chapters use the same
type, palette, transition and end card. One production, not seven.

## Visual system

- **Warm + technical.** Charcoal/cream, the yellow-sheep gold as the brand
  accent, **ice blue only for Freeze** (the visual signature). No purple
  gradients, no generic AI glow.
- **Real UI.** Show the actual Workload table, the real numbers, the ice and
  the Dock badge. The product's honesty is the brand; do not stage fake data.
- **One idea per shot.** A caption underneath states the action, the way V150
  does. The app's own guide already has the copy tone: plain, calm, no hype.
- **The sheep is the invariant.** In the master, the yellow sheep stays in the
  Dock while the user's apps and agents change around it. That is V091's
  structure, almost unchanged.
- **Sound.** Soft tick for the timer, a crackle for the freeze, a water-drop
  melt for unfreeze, a calm bed. A short English VO optional; always ship
  English + Chinese captions.

## Master film — V091 adaptation (~24s)

| Time | Shot | Caption / VO |
|---|---|---|
| 0–3s | The Dock; the yellow sheep; surrounding apps (Chrome, ChatGPT, Orca, Xcode) change; the sheep stays | “The work keeps changing.” |
| 3–7s | Lid closes; the build/timer continues; the Dock sheep holds | “The Mac shouldn't stop.” |
| 7–12s | Quick cuts: Workload numbers; a frozen window under ice; Focus block; Disk reclaim | “Stay awake. Stay cool. Stay focused.” |
| 12–17s | The ice melts; the Dock badge goes from 1 to 0; the app resumes | “Even the frozen ones come back.” |
| 17–24s | Remove the surroundings; only the sheep in the Dock; end card | “Close the lid. Stay awake.” / Sheep. |

Adapt V091's palette from blue to gold/cream and its Notion icon to the yellow
sheep. Keep the Dock horizontal and the icon silhouette continuous.

## Feature chapters — V150 adaptation

Each chapter starts on the full Workload window, pushes into one area, keeps a
fixed caption below, and shows **one action + one result**. 12–20s each.

### 1. Lid close / Keep awake
- Full Timer window → press 2h → lid closes → progress continues.
- Caption: “Close the lid. The build doesn't stop.”
- Proof: the timer, the battery guard, the helper.

### 2. Freeze / Unfreeze (the hero)
- Full Workload window → push into a row → Freeze → the window under ice.
- CPU drops to 0.0%; the Dock badge appears.
- Caption: “Paused. CPU zero. Memory still there.”
- Click Unfreeze → the ice melts radially → the session resumes.
- Caption: “Unfreeze the whole session — no Terminal kill.”
- This is the most distinctive visual; make it the pilot.

### 3. Workload / Core (the honest one)
- Full Workload → Core column; live badge + Full/Eco/Auto.
- Caption: “The badge is what macOS is doing. The buttons are the rule you set.”
- Show a binary row: “follows Orca” → choose the launcher rule.
- Caption: “Full is the normal scheduler, not a P-core pin.”
- This film sells trust, not speed.

### 4. Focus Shield
- Focus tab → Block an app → open it → the challenge → pass.
- Caption: “Friction, not a lock. No Accessibility. No password.”
- End on the app being usable after the challenge.

### 5. Disk
- Disk tab → scan → reclaim → “never your history”.
- Caption: “Only what the tool can rebuild.”
- Short, 10–12s.

### 6. Dock recovery
- Freeze an app → the sheep Dock icon badge → right-click → Unfreeze.
- Caption: “A frozen app can't answer its own Dock icon. The sheep can.”
- 8–10s; ideal vertical.

### 7. Agent sessions (when shipped)
- Agent sessions section → per-session/project rule.
- Caption: “Steer the session, not the shell.”
- Hold until the feature is real; do not advertise it yet.

## Social cuts — V260 adaptation

Each is a sentence on black + one interaction on white (or charcoal/cream):

1. “Your build didn't stop when the lid closed.” → timer.
2. “Freeze a runaway in one click.” → ice + CPU 0.
3. “Unfreeze without killing the Terminal.” → melt + session resumes.
4. “Full isn't a P-core pin. It's the honest normal.” → Core column.
5. “Friction, not a lock.” → Focus challenge.
6. “Only rebuildable caches.” → Disk reclaim.

6–10s, 1080×1920, burned-in captions; reuse the master's music and type.

## Production path (no install)

1. Download the V091 and V150 `motion.md` packages from their template pages.
2. Unzip into a local `promo/templates/` (gitignored; reference JPGs stay out of
   the repo).
3. Open `preview.html` in a browser; replace the sample brand, copy, palette
   and assets. Use the real app screenshots/recordings for the interface
   sections.
4. Record the browser stage at 1920×1080/60 with QuickTime; or render on the
   existing OpenMotion/HyperFrames host.
5. Cut the master and verticals with `ffmpeg`; add captions; loudness −14 LUFS.
6. Put the master on the landing, the chapters in the feature sections, and the
   verticals on social.

The 48-second film already in the landing can supply the lid/build footage and
music; the new films should reuse its strongest shots, not start from zero.

## Recommended first three

1. **Freeze / Unfreeze pilot (15s)** — V150 structure; the ice is the product's
   signature; it proves the pipeline.
2. **Master (24s)** — V091 adaptation; the Dock sheep; use the pilot's ice shot.
3. **Keep awake (15s)** — V150; the core promise, and the easiest footage.

Then Focus, Disk and Dock recovery.

## Next decision

Pick the master name and brand before shooting: the current recommendation is
**Sheep** as the product, **Yellow Sheep** as the house brand, **SheepMacie**
as the CLI/codename (see `docs/NAMING.md`). The films can use “Sheep” in the
Dock and “Yellow Sheep” on the end card; wait for the rename decision before
burning the name into the master.

If approved, the next step is the 15s Freeze pilot: adapt V150's HTML to the
app's dark/cream palette, insert real Workload and ice footage, record, and
show it.
