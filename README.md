# SignalStrap

A **Signal companion client for the Apple Watch** — a standalone watchOS app that
links to your existing Signal account by scanning a QR code, so you can read and
reply to messages from your wrist without your phone nearby.

> ⚠️ **Independent project.** SignalStrap is not affiliated with or endorsed by
> Signal Messenger LLC. It speaks Signal's protocol as a *linked device* using
> the open-source [`libsignal`](https://github.com/signalapp/libsignal) library,
> the same way the official desktop and iPad clients do. "Signal" is a trademark
> of Signal Messenger LLC.

## Highlights

- **Links via QR code.** The watch shows a QR code; you scan it in the phone
  app under *Settings → Linked Devices → Link New Device*. No re-registration,
  no separate phone number.
- **Standalone on cellular.** Once linked, the watch talks to Signal's servers
  directly over its own network connection — the paired phone can be off or out
  of range.
- **Desktop-style fetching (no push, no bridge, no trust).** Like Signal Desktop,
  the app has no push notifications: while open it holds a websocket and streams
  new messages live; watchOS **background app refresh** periodically wakes it to
  drain the queue when it's closed. This keeps the app fully standalone on the
  real Signal network and requires trusting no third-party server. (The trade-off
  is that background delivery is delayed and system-throttled, not instant — the
  same limitation Signal Desktop has when closed.)
- **Voice messages.** Record and send voice notes; play back the ones you
  receive, with an inline scrubber.
- **Image viewing.** Received photos open full-screen with pinch- and
  Digital-Crown zoom.
- **Common responses.** A customizable set of one-tap canned replies for fast,
  glanceable answers.
- **End-to-end encrypted.** All message crypto runs through `libsignal`; ratchet
  state and identity keys live in the watch keychain and never leave the device.

## Interface

The UI is built from the ground up for watchOS with SwiftUI:

| Screen | Purpose |
| --- | --- |
| **Link Device** | QR-code onboarding flow |
| **Conversations** | Carousel list with unread badges and relative timestamps |
| **Conversation** | Message bubbles, text/dictation composer, quick replies, push-to-record voice |
| **Image Viewer** | Full-screen zoom/pan with Digital Crown |
| **Responses** | Add / delete / reset your common replies |
| **Settings** | Account info and unlink |

## Architecture

```
SignalStrap/
├── App/                  App entry point + AppState coordinator
├── Core/
│   ├── Protobuf/         Minimal wire codec + Signal message definitions
│   ├── Crypto/           HKDF/AES-CBC/HMAC, ProvisioningCipher, attachment crypto
│   ├── Networking/       Service config, REST client, multiplexed websocket
│   ├── Signal/           Protocol stores, linking, prekeys, send/receive, attachments
│   ├── Storage/          Keychain, conversation store, media cache, quick replies
│   └── Media/            Voice recorder & player
├── Models/               Message & Conversation domain models
└── Features/             SwiftUI views (Linking, Conversations, Voice, Media,
                          QuickReplies, Settings)
```

### How linking works

SignalStrap provisions itself as a **linked device**, mirroring Signal's linking
protocol:

1. The watch generates an ephemeral Curve25519 key pair and opens the
   provisioning websocket (`/v1/websocket/provisioning/`).
2. The server returns a provisioning **UUID**. The watch renders
   `sgnl://linkdevice?uuid=…&pub_key=…` as a QR code.
3. You scan it with your phone. The phone encrypts a `ProvisionEnvelope`
   (your account identity key, number, ACI/PNI, a provisioning code) to the
   watch's ephemeral public key.
4. The watch decrypts it (`ProvisioningCipher`: ECDH → HKDF → AES-CBC + HMAC),
   adopts the account identity, generates a fresh registration id + prekeys,
   and registers via `PUT /v1/devices/link`.
5. From then on it maintains an authenticated websocket to receive the live
   message stream.

### Messaging

- **Receive (fetch model):** `MessageReceiver` mirrors Signal Desktop. While the
  app is open it holds the authenticated websocket, draining whatever the server
  has queued (`PUT /api/v1/message`) until the server's `PUT /api/v1/queue/empty`
  marker says the device is caught up, and sends `GET /v1/keepalive` pings to hold
  the socket open. While the app is closed, a watchOS background-refresh task
  (`AppDelegate` + `BackgroundRefreshScheduler`) calls `fetchAndDrain` — a one-shot
  that opens the socket, drains to the empty marker (bounded by a deadline), and
  disconnects. There is no push and no external bridge. Each envelope runs the
  appropriate `libsignal` cipher by type, then decodes `Content` → `DataMessage`,
  downloading and decrypting any attachment. This includes **sealed sender**
  (unidentified sender) — Signal's default inbound path — where the outer layer is
  decrypted to a `UnidentifiedSenderMessageContent`, the sender certificate is
  validated against Signal's production trust root, and the recovered sender
  identity drives the inner `signalDecrypt` / `signalDecryptPreKey` / `groupDecrypt`.
- **Send:** `MessageSender` fetches the recipient's prekey bundle, establishes
  `libsignal` sessions per device, encrypts the serialized `Content`, and posts
  the ciphertext bundle to `PUT /v1/messages/{aci}`.
- **Attachments:** encrypted with a random per-blob key (AES-256-CBC + HMAC +
  SHA-256 digest), uploaded to / downloaded from the Signal CDN, cached locally
  as decrypted files.

## Building

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate          # produces SignalStrap.xcodeproj from project.yml
open SignalStrap.xcodeproj
```

Select the **SignalStrap** watchOS scheme and run on a cellular-capable Apple
Watch (watchOS 11+). The Swift Package Manager dependency on `libsignal`
resolves automatically on first build.

## Scope & status

This is a focused first version. It covers 1:1 conversations, text, voice
messages, image viewing, customizable quick replies, **inbound sealed-sender
decryption**, and **desktop-style fetch delivery** (live socket while open,
background-refresh catch-up while closed).

Delivery is intentionally fetch-based: there is **no push**. Real-time push from
Signal's production servers is not possible for a third-party app (APNs is bound
to the official app's bundle id), and any always-on "notification bridge" would
have to be a linked device the user must trust — so fetching is the only design
that stays both standalone and trustless. Background delivery is therefore
delayed and system-throttled, exactly like Signal Desktop when closed.

Deliberately **out of scope** for now: group messaging (sealed sender
group/sender-key messages decrypt, but the `groupV2` context is not modeled, so
they surface as a 1:1 from the sender), disappearing messages, reactions, link
previews, and contact/profile sync. The code is structured so
these can be layered on: envelope handling, the attachment pipeline, and the
protocol stores already generalize beyond what the UI surfaces today.

A few protocol calls (device registration payloads, CDN upload form, prekey
bundle JSON) target the `libsignal` 0.60.x API and Signal's current service
endpoints; the exact request/response shapes track the upstream server and may
need version bumps as it evolves.
