# Naming notes

2026-12-05. Saved for later; the app is **not** being renamed yet.

The product outgrew “MacClosedAwake”: it now also freezes and kills runaways,
blocks distracting apps, and cleans rebuildable caches. The keep-awake session
is still the heart, but it is no longer the whole product.

## What the name has to carry

- **The mascot.** The yellow sheep is the brand already; the name should let the
  drawing do the explaining.
- **The stance.** This is a shepherd, not a warden. The app keeps watch so the
  owner can rest or work; it does not nag, gamify, or lock things. “Friction,
  not a lock” is the Focus rule, and it is a good test for a name: a name that
  promises control is the wrong promise.
- **The job.** Keep the Mac doing what it was asked to do — awake, cool,
  unblocked, uncluttered — while the owner is away.
- **Practicality.** It has to survive a Dock label, a menu bar, a DMG, a Homebrew
  cask, and a sentence in a release note.

## Shortlist

| Name | What it says | Strengths | Risks |
|---|---|---|---|
| **Sheep** | The mascot *is* the product | Short, calm, ownable with the yellow-sheep mark; scales to every feature without renaming again | Generic on its own; needs a subtitle (“Sheep for Mac — close the lid, stay awake”) and a strong icon |
| **SheepMacie** | A friendly, diminutive Mac sheep | Warm and memorable; the owner coined it; works as an app/CLI name (`sheepmacie`) | “Macie” reads as a personal name and hides the job; may sound like a toy next to a paid utility |
| **Sheep for Mac** | A sheep utility for the Mac | Unambiguous in a store listing; matches the current “X for Mac” phrasing | Long for a Dock label; “for Mac” is dated; weak as a bundle name |
| **Sheepdog** | The one who watches the flock | The guardian metaphor is exactly right: it works while you rest; naturally covers Focus and freeze | A dog, not the mascot; the word is used by other products; slightly more aggressive than the sheep |
| **Yellow Sheep** | The existing brand | Instant recognition for your audience; warm and specific | Describes the character, not the utility; long in a menu bar |
| **Nightwatch / Night Sheep** | The overnight shift | Evocative of long builds and closed lids | Crowded namespace; generic; narrows the product to nighttime |
| **Wool** | Soft, minimal | Very short; a nice wordmark | No verb, no job; reads as a fashion or textile brand |

## Recommendation

Use **Sheep** as the product name, with the descriptive line
**“Sheep for Mac — close the lid. Stay awake.”** Keep **SheepMacie** as the
affectionate app/CLI alias if the pun is wanted; it can live in the bundle
display name while the landing page and store listing say Sheep.

This follows the philosophy: a sheep is calm, the shepherd keeps watch, and
nothing in the name promises to lock the owner in. “SheepMacie” is the playful
variant; “Sheepdog” is the guardian variant if the brand ever wants a more
protective tone. Names built on *lock*, *guard*, *control* or *focus cop* are
the wrong promise — the product is on the owner’s side.

## Update 2026-12-05 — after the product-scope review

The app now covers awake + workload + focus + clean, and the next features
(App Intents, Rituals, auto keep-awake, agent-native rules) make it a work
companion rather than a sleep switch. “MacClosedAwake” now describes only one
of its jobs.

- **Product name:** **Sheep**
- **House brand:** **Yellow Sheep**
- **CLI / codename:** **SheepMacie**
- **If one name everywhere:** **Yellow Sheep** (distinctive, already the brand,
  owns the mascot; longer and less descriptive).
- **If the brand wants playfulness:** **SheepMacie** as the product (most
  ownable/searchable; may sound like a toy next to a paid utility).

See `docs/PRODUCT-IDEAS.md` for the feature bets that the name has to carry.
The rename is still not applied; keeping `com.onezion.mac-closed-awake` and the
repo name until the owner decides is the safe path.

## If the rename happens

- Change `CFBundleDisplayName` / `CFBundleName` and the `.app` filename; keep
  the bundle identifier `com.onezion.mac-closed-awake`. TCC (notifications),
  the login item and the config directory are keyed to the identifier, so a
  display-name change keeps permissions and settings; a new identifier resets
  them.
- Keep the repo and cask name `mac-closed-awake` until the product identity is
  settled; changing the GitHub repo breaks links, Homebrew taps and release
  URLs.
- The helper (`com.mca.helper.v3`) and socket path do not need to change.
