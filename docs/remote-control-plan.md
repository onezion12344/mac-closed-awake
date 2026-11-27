# Remote control — design notes (planning only, not implemented)

Goal: control MacClosedAwake from iOS and Android — read status, start a
timed/Forever session, stop it — without exposing the Mac to the public
internet. This document is a plan; no code exists yet.

## What already exists

- The helper listens on `/tmp/com.mca.helper.sock`, mode 0600, same user.
  Commands: `ENABLE`, `DISABLE`, `STATUS`, `LOWPOWER_ON/OFF/STATUS`,
  `SLEEPNOW`. Replies are `OK`, `0`/`1`, `ERR: …`.
- The MCP server (`mcp/server.ts`) and the Claude Code skill already drive
  that socket from this Mac.
- The app is ad-hoc signed and not notarized; there is no Mac App Store path.

## Recommended: tailnet-only HTTP bridge + Tailscale Serve

```
iPhone / Android ── WireGuard ──► Mac (tailnet IP)
                                   │ 127.0.0.1:47823  mca-remote
                                   └─ /tmp/com.mca.helper.sock
```

- Add a small `mca-remote` target (Swift, Foundation `NWListener` or a tiny
  HTTP parser) that listens on **127.0.0.1 only** and translates HTTP to the
  helper protocol. It must not shell out; it reuses the same client code.
- Expose it on the tailnet with `tailscale serve --bg https / http://127.0.0.1:47823`.
  Nothing binds to `0.0.0.0`, no router port-forward, no public DNS.
- `tailscale serve` injects `Tailscale-User-Login`; accept only the owner's
  login as a second factor beside the bearer token. `funnel` (public) is
  explicitly out of scope.
- The Singapore exit node / proxy is not part of this path; tailnet traffic
  is direct or DERP-relayed, and an exit node only changes internet egress.

Endpoints (draft):

| Method | Path | Body | Returns |
|---|---|---|---|
| GET | `/status` | — | `{sleepDisabled, kind, remaining, helperVersion}` |
| POST | `/start` | `{seconds: 3600}` or `{forever: true}` | session snapshot |
| POST | `/stop` | — | session snapshot |
| GET | `/rules` | — | core rules summary (read-only phase 1) |

Auth: 32 random bytes, base64url, stored in the login Keychain, shown once in
Settings → Remote. Constant-time compare, 10 req/min rate limit, every call
logged to `~/.mca/remote.log`. A Settings switch binds/unbinds the listener.

## Clients

- **iOS**: App Intents + Shortcuts ("Start Forever", "Stop") and a Lock Screen
  widget. Shortcuts can call HTTPS with a bearer header without a custom app;
  a small SwiftUI app can come later.
- **Android**: a Tasker HTTP Request shortcut or a 40-line Kotlin app. No
  background service needed — control is request/response.
- Both are thin HTTP clients; nothing platform-specific in the protocol.

## Alternative: relay (OpenRelay-style)

If the phone cannot run Tailscale, the Mac opens an **outbound** WebSocket to
a relay, and the phone connects to the same relay. No inbound port either way.
Cost: the relay sits in the control path and must be treated as untrusted —
end-to-end token auth, TLS pinning, and a relay that cannot replay commands.
This is a fallback, not the default; Tailscale already solves NAT traversal
with WireGuard and identity.

## Phases

1. `mca-remote` on localhost + `tailscale serve`; status/start/stop; token auth.
2. iOS Shortcuts/Intents and an Android HTTP shortcut; document both.
3. Optional relay fallback; widgets; push notification when the battery guard
   is about to stop a session.

## Open questions

- Is Tailscale installed on the phone(s) already? (Assumed yes — sg proxy VM
  and phone access exist.)
- Should control work outside the tailnet? If yes, phase 3 becomes required.
- Do we want freeze/thaw and per-app rules remotely, or sleep control only?
  Phase 1 is sleep control only; freeze is a bigger blast radius.

## Non-goals

- Exposing the Unix socket itself over the network.
- Running the bridge as root. It only needs the same user as the helper.
- Public relay by default; no unauthenticated endpoint, ever.
