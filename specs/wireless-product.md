# Wireless sharing (product spec)

> Status: **draft spec. W0 and W2a done** (`Packages/SharePadWire`, spike rebuilt on
> it; measured on home Wi-Fi 2026-10-02). The latency tail is accepted for v1 as a
> known gap ([#160](https://github.com/jonyardley/SharePad/issues/160)). **W1 and W2b
> built**; their hardware check on an iPad mini passed 2026-10-03, bar two items
> (§10). Wireless ships in every Mac build from 1.3.0 (#192).
> Follows the GO verdict in
> [`specs/wireless.md`](wireless.md#spike-result) (2026-10-01). Touches the
> capture pipeline, the state reducer, permissions and the share-window model, so
> every phase below gets Plan mode before code. Reference code is the throwaway
> spike in [`spike/wireless/`](../spike/wireless/); none of it is copied into
> `Sources/SharePad/` as is.

## 1. Problem

Over USB, the iPad appears in the Mac's share window with no setup. Some paid
users want to lose the cable so they can draw away from the desk. The spike showed
a LAN stream is good enough for live drawing (median ~45 ms glass to glass, 60 fps,
smooth strokes) but has a tail of 120 to 150 ms readings, and it streamed only its
own canvas. This spec settles how wireless ships: the iPad app, how the Mac app
takes a second kind of feed without breaking its non-negotiables, how the link is
secured on a shared network, how the tail is handled, and in what order it is built.

## 2. Scope

**In:** a free iPadOS companion app, a wireless source in the Mac app alongside
USB, QR pairing with an encrypted link, the keyframe fix, and the screens in §9.

**Out (unchanged from DESIGN.md §1):** audio, recording, annotation on the Mac,
multi-iPad mosaics, streaming beyond the local network, virtual camera.

**Deferred to a later phase (§10, W6):** sharing the *whole* iPad screen (any
app) through a ReplayKit Broadcast Upload Extension. Version 1 streams the
companion app's own canvas only.

## 3. Key decisions

| # | Decision | Choice | Why |
|---|---|---|---|
| 1 | What the iPad streams | **The companion app's own canvas first** (in-app ReplayKit, the spike's proven path); **whole screen later** through a Broadcast Upload Extension | In-app capture only records the capturing app, so v1 is a whiteboard app. The extension's ~50 MB memory cap is unproven at iPad resolution and needs its own spike (W6) |
| 2 | Distribution | **App Store, free.** TestFlight for the beta (W3 to W5) only | TestFlight builds expire after 90 days and external testers wait on beta review: fine for a beta, wrong as the channel |
| 3 | Licensing | **The Mac licence covers wireless.** The iPad app has no purchase, no licence check and no link to buy | One product, one price. App Store guideline 3.1.1: nothing is sold or unlocked on the iPad, so there is no in-app purchase; 3.1.1(a): no calls to action to buy elsewhere |
| 4 | Trial | Wireless counts against the existing Mac trial meter (`specs/licensing.md` §5). The paired iPad's id stands in for `sessionDeviceID` | The gate already lives in the share window, so it covers any source. No iPad-side gate to build |
| 5 | Source owners | **One owner per source.** `CaptureController` keeps the `AVCaptureSession`; a new `WirelessReceiver` owns the listener, the connection and the decoder. Both sit behind one protocol. `AppModel` picks the active one | Extends Non-Negotiable 1 instead of breaking it: nothing outside a source touches its pipeline |
| 6 | USB versus wireless | **Cable wins** when both are present, unless the user picks otherwise in the source picker. A Wi-Fi pick lasts until the app quits (W4, decided 2026-10-03). A feed already showing frames keeps the window until the cable shows frames too | The cable is lower latency and needs no radio. Plugging in mid-call must not lose the share |
| 7 | Pairing | **QR code** shown on the Mac, scanned by the iPad, carrying a one-time 120-bit code; typing the same code is the fallback. The code only opens a pairing channel, inside which the Mac hands over a fresh 256-bit secret | Physical presence to pair, no weak short code to brute force, and the code is worthless once used (§6) |
| 8 | Link security | **TLS 1.2 ECDHE-PSK with that secret** (Network.framework), one secret per pair | Only paired iPads can feed the share window; the drawing is encrypted on the network, with forward secrecy |
| 9 | Keyframes | **Every 10 s as a safety net, plus on demand** from the Mac; burst-capped bitrate; a send-queue cap that drops and recovers instead of queuing | Fixes the 0.5 s keyframe bug; the remaining tail is a Wi-Fi stall, accepted for v1 (§8, [#160](https://github.com/jonyardley/SharePad/issues/160)) |
| 10 | Wireless is opt-in on the Mac | The listener only runs once the user has paired an iPad (or opened the pairing window) | USB-only users never see a local-network prompt and nothing new listens on their network |

## 4. The iPad app

### What it is

A single-canvas whiteboard that streams to a paired Mac while it is open. It is a
**separate Xcode target** in this repo (`Sources/SharePadPad/`, generated by the
same `project.yml`), bundle id `com.jonyardley.sharepad.ipad`, iPadOS 17+.

### What it shows

1. **Pairing** (first run, or no paired Mac): a line saying the Mac app is needed
   too (sharepad.co, plain text), one line of instruction, a **Scan code**
   button (camera), and **Type the code instead**.
2. **Canvas** (everything else): a full-screen PencilKit canvas with Apple's own
   tool picker (`PKToolPicker`: pens, eraser, lasso, ruler, colours), a slim top
   bar with the **connection pill**, undo, redo, **Clear**, and a paper menu
   (plain, grid, dots; light or dark paper).
3. **Settings sheet**: paired Macs (name, last used, **Forget**), Help and
   Privacy rows, the app version, and a footer naming SharePad for Mac and
   sharepad.co as plain text. Nothing else.

The canvas is always usable, connected or not. Streaming starts automatically
when the paired Mac is found and stops when the app leaves the foreground. There
is no Start button: the zero-ritual promise is "open the app".

The app is upright portrait only, so upside-down portrait goes too. The iPad
never sends frame orientation to the Mac, so the Mac draws every frame
unrotated and a turned iPad showed the canvas sideways and stretched (#163,
confirmed on an iPad mini, 2 Dec 2026). An iPad in a landscape-only stand or
keyboard shows the app sideways. The lock relies on `UIRequiresFullScreen`,
which iPadOS 26 deprecated. If Apple stops honouring it, the sideways view
returns. #163 brings back all four orientations and covers that case.

The connection pill has five states: **Live on {Mac}**, **Looking for {Mac}…**,
**Paused on your Mac** (the Mac trial paused sharing, or another iPad is sharing;
**Sharing over the cable to {Mac}** when the cable took over),
**Local network is off** (with a Settings button), and **Not paired**.

### Keeping app chrome out of the share

In-app capture records the whole app window, toolbar included. The sender sends
the canvas rectangle (in pixels) with every config message, and the Mac crops to
it on the display layer (`contentsRect`). The call sees only paper and ink, and
the share window's aspect lock follows the canvas, not the iPad.

The rectangle also excludes the tool picker: the crop keeps the largest clear
strip beside it. PencilKit reports no frame for a movable picker, and the iPadOS 26
palette always is one, so the app measures the palette from its own window hierarchy
every display frame (`PaletteLocator`). The palette is drawn in process, as
`PKDrawingPaletteView` inside `UITextEffectsWindow` (observed on iPadOS 27,
2026-10-02). If the palette is visible but cannot be found (say the class is
renamed), frames are held and the pill says sharing is paused. Anything the app presents over the
canvas (the paper popover, the settings sheet) holds frames back until it has
closed and its animation has finished, so the Mac shows the last clean frame. A
frame with no known canvas rectangle is never sent (W3a, `CanvasCrop` and
`FrameGate`).

### What it stores

The current drawing (one `PKDrawing`, kept until **Clear**), the paired Mac's
identity and secret (Keychain, this device only, not synced), and the paper
choice. No history and no iCloud. The drawing can be saved as an image or a PDF
(#196); nothing else leaves the iPad except the stream to the paired Mac.

### Licence of the source code

GPLv3 with an App Store additional permission (§11, item 1). The Mac app is
GPLv3, which the App Store's usage rules are widely held to conflict with; the
added permission resolves that while keeping the code open.

## 5. How a wireless feed fits the Mac app

### Component model

```
                        ┌──────────────┐
            intents     │   AppModel   │  picks the active source,
   views ─────────────▶ │  (reducer)   │  hosts its layer in the window
                        └──────┬───────┘
                 FeedSource    │    FeedSource
            ┌──────────────────┴───────────────────┐
            ▼                                      ▼
   ┌─────────────────┐                   ┌──────────────────┐
   │CaptureController│ owns the one      │ WirelessReceiver │ owns NWListener,
   │                 │ AVCaptureSession  │                  │ the connection,
   └────────┬────────┘                   └────────┬─────────┘ VTDecompressionSession
            │ AVCaptureVideoPreviewLayer          │ AVSampleBufferDisplayLayer
            └──────────────┬──────────────────────┘
                           ▼
          ShareWindow (PreviewView hosts whichever layer is active)
```

- **`FeedSource` protocol** generalises today's `CaptureControlling`: `stop`,
  `awaitFrame(timeout:)`, `setThumbnailActive`, the layer to host, the thumbnail
  layer and a stream of frame sizes. `CaptureControlling` refines it with the
  USB-only `start(deviceID:)`, `resume` and `restarts`; `WirelessFeeding` with a
  plain `start` and a status stream. `CaptureController` conforms with no
  behaviour change. (As built in W1: `start` and `resume` don't fit both sources,
  so they moved to the refinements.)
- **`WirelessReceiver`** is the only code that touches the network or the
  decoder. It renders into one `AVSampleBufferDisplayLayer` it owns, and fans the
  same decoded buffers to the popover thumbnail through the existing
  `FrameThrottle` (~15 fps, only while the popover is open). There is still one
  pipeline per source and one owner per pipeline.
- **`PairingStore`** (Keychain) holds paired iPads: id, name, secret. Pure
  logic around it (expiry, single use) is unit-tested.
- **Wire format** moves out of the spike into a local Swift package,
  `Packages/SharePadWire`, used by both targets. It is first-party code, so it
  is not a new dependency.
- **One source runs at a time.** When the cable takes over, the wireless link
  stays connected but the iPad is told to pause encoding (a `pause` message), so
  neither the radio nor the battery pays for a hidden feed.

### Share window

`PreviewView` already hosts any `CALayer`, so the window needs no new view.
Switching source swaps the hosted layer and re-applies the aspect lock from the
new frame size. The trial overlay stays the `ZStack` layer over the preview, so it
covers wireless for free. `WindowSharing` is unchanged.

**Short drops are held, not shown.** A Wi-Fi blip of a second or two is normal.
On link loss the window keeps the last frame for up to **5 seconds** while the
popover says **Reconnecting…**. Anything drawn inside the share window would go
out to the call, so the hold shows nothing there. Past 5 seconds the normal
disconnect path runs: hide the window, raise the lost-share banner
(`specs/mid-call-disconnect.md`) with a Wi-Fi variant.

### State reducer

Today's reducer gates every state on camera permission. A wireless feed does not
need the camera, so permission becomes a property of the USB source only:

```swift
struct SourceInput { let available: Bool; let running: Bool; let failed: Bool }

static func reduce(camera: CameraAccess,
                   usb: SourceInput,
                   wireless: SourceInput,
                   localNetwork: LocalNetworkAccess,
                   preferred: FeedKind?) -> AppState
```

- The **active source** is derived, not stored: the preferred source if it is
  available, else USB if the camera is granted and an iPad is plugged in, else
  wireless if a paired iPad is connected.
- `AppState` gains the active source on `starting`, `live` and `failed`
  (`.live(.wireless)`), so views read one value.
- Camera denied **with** a wireless feed live is `live`, with the camera hint
  shown underneath for the cable.
- New state **`localNetworkDenied`**, reachable only when wireless is set up.
  macOS 15+ asks for local-network access the first time the listener starts.
  The denial surfaces in the popover with an **Open System Settings** button
  (Non-Negotiable 6). Detecting it: see §11, item 4. Camera states outrank it
  (`checkingPermission`, `permissionDenied`, `permissionRestricted` show first,
  since the cable is the shipping path), and any active source outranks both.
- The bounded first-connect retry (`specs/first-connect-retry.md`) stays
  USB-only. Wireless has its own reconnect hold (above).

Every new branch ships with reducer tests, the way the USB states have them.

### Source picker

The existing picker shows when there is more than one source. Wireless entries
read "{iPad name} · Wi-Fi", cabled ones "{iPad name} · Cable". The last pick is
remembered by id through the existing `DeviceSelection`; a Wi-Fi pick is held in
memory only, so a relaunch goes back to the cable. If the same iPad is both
plugged in and streaming, both entries show; cable is the default.

### Status item

No new symbol. The menu bar renders symbols in one colour, so a fourth state would
be hard to tell apart. Live is live, whatever the source. The popover names the
source.

### Info.plist and entitlements

- Mac: add `NSLocalNetworkUsageDescription` and `NSBonjourServices`
  (`_sharepad._tcp`). The app is not sandboxed, so no network entitlement.
  `SharePad.entitlements` stays camera only. Both keys are in the target's `info:`
  in `project.yml` (#192; Debug only until 1.3.0), and `just verify-app` fails a
  product missing either.
- iPad: `NSLocalNetworkUsageDescription`, `NSBonjourServices`,
  `NSCameraUsageDescription` (QR scan only). No microphone key: ReplayKit is
  started with the microphone off.

## 6. Pairing

### Threat model

A shared office network with other people's Macs and iPads on it. What must never
happen:

1. Someone else's iPad appearing in your share window mid-call.
2. Someone on the network watching what you draw.
3. Pairing by accident, or from another room.

### Flow

1. On the Mac: popover › **Pair an iPad…** opens a small pairing window. It is a
   window, not the popover, because the popover closes when focus leaves it and
   the user is about to pick up the iPad.
2. The window shows a QR code and, underneath, the same code to type
   (24 characters, six groups of four, Crockford base32: no I, L, O or U, and
   typing O, I or L is read as 0 or 1). That is 120 random bits. It expires after
   **5 minutes** and is single use. The Mac starts advertising `_sharepad._tcp`
   only now.
3. On the iPad: scan the code, either with **Scan code** in the app or with the
   iPad's own Camera app. The QR is a link, `https://sharepad.co/pair#v1.<code>`.
   It is a universal link: with the app installed it opens straight into pairing;
   without it, Safari opens a small sharepad.co page that sends the user to the
   App Store (§9). The code sits after the `#`, which browsers never send to a
   server. The iPad tries each advertising Mac with the code until one accepts it
   (a wrong Mac fails the handshake).
4. Over that pairing channel the iPad proves the code, both sides say hello (id
   and name), and the Mac sends a **fresh 256-bit secret** and a pairing id. The
   iPad stores them and confirms; only then does the Mac store its side and close
   the channel. The iPad reconnects on the new secret. The code never becomes the
   long-lived key, so a code that leaks after use is worthless.
5. Both screens confirm: "Paired with {Mac}" and "Paired with {iPad}". The
   pairing window closes itself after 2 seconds.

Unpairing works from either side (Mac popover › paired iPads › **Forget**; iPad
settings › **Forget this Mac**). Forgetting on one side makes the next connection
fail on the other, which then shows **Not paired**.

### Pairings are long-lived

Pairing happens once per iPad and Mac. The 5-minute limit applies only to the
one-time code, never to the pairing. After that:

- **No expiry and no secret rotation.** A pairing lasts until Forget. A lost
  iPad is handled by Forget on the Mac.
- **Not synced through iCloud.** A new Mac or a reinstalled iPad pairs again,
  once.
- **An iPad remembers every Mac it has paired with** (home and work) and streams
  to whichever it finds. If two are on the same network it picks the one used
  last; the settings sheet lists them, with Forget on each.
- **Mac switch: "Allow wireless iPads"** in the popover, on once something is
  paired. Off stops the listener (a café, hotel Wi-Fi) without unpairing.
- **The Mac lists paired iPads** with name, last connected and Forget.

### Repairing a broken pairing

A pairing breaks when one side loses its secret: Forget on one side only, the
iPad app reinstalled, or a Mac restored without its Keychain. The TLS handshake
then fails, and both sides say so instead of failing silently
(Non-Negotiable 6):

- **iPad:** the pill reads **Not paired with {Mac}** with **Pair again…**, which
  opens the pairing screen.
- **Mac:** the iPad's row in the paired list reads **Needs pairing again** with
  **Pair again…**, which opens the pairing window.
- Re-pairing replaces the old entry for that device instead of adding a second
  one. Nothing else changes: preferences and the trial meter carry over.
- A handshake can also fail for a passing reason (a network blip mid-handshake).
  Both sides only mark a pairing broken after **three** failed handshakes in a
  row, so one bad moment never asks the user to re-pair.

### The link

- **TLS with a pre-shared key** through Network.framework
  (`sec_protocol_options_add_pre_shared_key`), the approach Apple's own
  peer-to-peer sample takes ([Building a custom peer-to-peer protocol,
  Apple](https://developer.apple.com/documentation/network/building_a_custom_peer-to-peer_protocol)).
  Both ends pin **TLS 1.2 with `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256`**
  (open question 3). The key is derived (HKDF-SHA256) from the 256-bit pairing
  secret; the PSK identity is `co.sharepad.link.v1:` plus the pairing id. A peer
  without the secret fails the handshake and never reaches the decoder.
- **The server cannot tell which key a client used**: Network.framework gives the
  listener no way to read the negotiated PSK identity. So the first message on
  every link is `authenticate`: the pairing id plus an HMAC, under a key derived
  from the secret, over the session's exported keying material (RFC 5705). It is
  bound to that one TLS session, so it cannot be replayed, and to one pairing, so a
  paired iPad cannot claim another's id. A per-connection gate (`LinkGate`) lets
  nothing through until that proof checks out and the hello's device id matches
  the pairing. This matters for the trial meter, which is keyed to that id.
- The Mac accepts **one** wireless stream at a time. A second paired iPad that
  connects while one is live is told **Paused on your Mac** and listed in the
  source picker.
- The pairing secret is never shown again after pairing, never synced and never
  sent to any server. The link stays on the local network.

### Known gaps, accepted for v1

- ~~**Forward secrecy depends on the TLS mode.**~~ Settled in W2a (open question
  3): we pin the ECDHE-PSK suite, which has it.
- **A Mac cannot say which iPad failed a handshake.** A failed TLS handshake
  carries no identity the listener can read, so the Mac side of the three-strikes
  rule cannot attribute failures to a paired iPad. The iPad side can (it knows
  which Mac it dialled). On the Mac, **Needs pairing again** shows only when the
  iPad tells it (W2b: a best-effort note on Forget while connected) or the user
  re-pairs, which replaces the row. W2b also counts a failed `authenticate` proof
  for a known pairing (`specs/wireless-pairing-ui.md`, decision 2).
- **An attacker on the network during the 5 minutes** could pose as the Mac to the
  iPad and test guesses at the code offline. With 120 bits that is out of reach;
  with a short code it would not be (open question 9). Network.framework has no
  public password-authenticated key exchange (PAKE) that would make a short code
  safe.
- **The PSK identity is sent in the clear.** TLS 1.2 does not encrypt it, so each
  connection shows `co.sharepad.link.v1:` plus that pairing's id to anyone on the
  network. It reveals nothing secret but lets an observer recognise the same iPad
  across connections. Accepted for v1; a rotating identity derived from the
  secret is the fix if it matters.
- **On the Mac, "this device only" is not enforced by the Keychain.** The Mac
  store uses the file-based keychain, which ignores the accessibility class and
  ties access to the app's code signature (ad-hoc Debug builds will prompt).
  Moving to the data-protection keychain needs a keychain-access-groups
  entitlement. **W2b kept the file-based keychain** for v1
  (`specs/wireless-pairing-ui.md`, decision 3).
- **The session proof relies on TLS 1.2 exporters**, which are strongest with the
  Extended Master Secret extension (RFC 7627). Both ends need the same PSK anyway,
  so the exposure is negligible.
- **A scan without the app installed leaves the link in Safari's history** on
  that iPad. Single use and the 5-minute expiry make it worthless by the time
  anyone could read it.
- **The QR is on screen while pairing.** If the user is sharing their *whole*
  screen in a call at that moment, the code goes out with it. `WindowSharing`
  marks the pairing window as unshareable, but whether every capture path honours
  that on current macOS is unverified. Single use and the 5-minute expiry bound
  the damage; W2 tests it in Zoom and Meet.

## 7. Privacy

The privacy page (`docs/privacy.html`) promises nothing leaves the machine bar
the update check. Wireless keeps that: the stream goes from the iPad to the Mac
on the local network and nowhere else. The page gets one new paragraph saying so,
and the iPad app gets an App Store privacy label of "Data not collected". Opt-in
telemetry (`specs/telemetry.md`) gains no new fields in v1.

## 8. Fixing the latency tail

### What the spike actually did

The spike encoder sets `MaxKeyFrameInterval` to `expectedFrameRate × 2` frames,
with `expectedFrameRate` left at 15. Capture ran at 60 fps, so the 30-frame cap
fired every **0.5 s**, before the 2 s duration cap ever applied. That matches the
1251 keyframes in 626 s. Each keyframe is several times the size of a normal
frame, sent in one burst over the radio, and the tail readings line up with that
pattern. The W0 measurement found the iPad's Wi-Fi link stalls on the same 0.5 s
period, so the keyframe fix alone does not remove the tail.

### Product settings

1. **Keyframe interval:** no frame-count cap. `MaxKeyFrameIntervalDuration` = 10 s
   as a safety net only.
2. **On-demand keyframes:** the Mac sends `requestKeyframe` on connect, after any
   decode error, after the display layer is flushed (sleep and wake, source
   switch) and after the send queue backs up (below). The iPad forces the next
   frame with `kVTEncodeFrameOptionKey_ForceKeyFrame`, at most one forced keyframe
   per 500 ms.
3. **Burst cap:** `DataRateLimits` at 1.5 × the average bitrate over one second,
   and again over a 100 ms window, so a keyframe is spread rather than dumped in
   one burst. Average bitrate 6 Mbps (the spike measured 2.4 Mbps of real use
   against an 8 Mbps target).
4. **Expected frame rate:** set from measured capture rate, not a constant,
   held between 15 and 60 fps so an idle canvas does not inflate the frame budget.
5. **Send-queue cap:** the sender caps the send queue by the age of its oldest
   frame handed to the connection but not yet sent. Above 150 ms, it stops
   encoding, waits for the queue to drain, then forces a keyframe. Nothing already
   encoded is dropped, so the decoder's reference chain stays intact. Latency
   stays bounded during a Wi-Fi stall, at the cost of a visible skip. A skip reads
   better than a growing delay.

### Measurement

The spike's telemetry (capture-to-decoded timing, keyframe count) moves into the
product behind a debug-build flag, so W0 can re-run the spike method against the
new settings. The original target was **capture-to-decoded p95 under 60 ms** and
**no camera reading above 100 ms** across 15 readings. The W0 measurement showed a
Wi-Fi stall the encoder cannot fix (below), so that bar moves from a W0 gate to a
W5 check.

#### W0 measurement (2026-10-02)

iPad Mini to MacBook over home Wi-Fi, spike sender and receiver, four runs.

Certain:

- Keyframes arrive every 10 s, as intended (7 in 68.8 s).
- Capture-to-decoded median is 18 to 24 ms. The original spike's ~45 ms was
  glass to glass, so the two are not directly comparable.
- p95 is 143 to 149 ms in every run, with 22 to 27% of frames over 60 ms.
- The slow frames come in bursts every 0.52 s: 6 to 8 small frames (~2.5 KB) held
  ~150 ms, then delivered together. Unrelated to keyframes or frame size.
- Turning peer-to-peer off on the link made no difference (the link was on en0
  Wi-Fi at both ends), so it stays on.
- Pinging the iPad from the Mac while streaming shows slow replies (41 to 152 ms)
  every 0.45 to 0.5 s. The stall is in the Wi-Fi link to the iPad, not in the
  encoder or the send queue.

Likely (medium confidence): the iPad's AWDL (peer-to-peer Wi-Fi) channel hopping,
which apps cannot switch off on iPadOS. Taking the Mac's own AWDL interface down
steadied its ping to the router (max 74 ms down to 8.6 ms) but left the stream
bursts unchanged.

#### Known gaps, accepted for v1

- **The iPad's Wi-Fi link stalls ~150 ms every 0.5 s** on home Wi-Fi, so p95 sits
  near 150 ms while the median is under 25 ms. Accepted for v1; follow-ups (putting
  the 5 GHz network on channel 149 or 44, the channels AWDL parks on, untested;
  routing the link over AWDL deliberately, as Sidecar does) are tracked in
  [#160](https://github.com/jonyardley/SharePad/issues/160).

## 9. Design

A clickable mockup of every screen below, in light and dark, is linked from the
PR. Text wireframes for review in the diff:

### iPad: canvas, live

```
┌──────────────────────────────────────────────────────────────┐
│ ● Live on Jon's MacBook Pro          ↶  ↷   Paper ▾  Clear  ⚙ │  ← cropped out
├┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┤
┊                                                              ┊
┊             the call sees only this area                     ┊
┊                                                              ┊
├┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┤
│              [ PencilKit tool picker ]                       │  ← cropped out
└──────────────────────────────────────────────────────────────┘
```

### iPad: pairing

```
┌──────────────────────────────────────────────┐
│                                              │
│        Pair with your Mac                    │
│                                              │
│   1. On your Mac, click SharePad in the      │
│      menu bar, then Pair an iPad…            │
│   2. Scan the code it shows.                 │
│                                              │
│   Each time SharePad connects to your Mac,   │
│   your iPad asks to record the screen.       │
│   Tap Allow.                                 │
│                                              │
│            [ Scan code ]                     │
│         Type the code instead                │
└──────────────────────────────────────────────┘
```

### Mac: popover, wireless live

```
┌─ SharePad ─────────────────── ⓘ ┐
│ ┌──────────────────────────────┐ │
│ │      live canvas thumbnail    │ │
│ └──────────────────────────────┘ │
│ Live · Jon's iPad · Wi-Fi        │
│ [ Jon's iPad · Wi-Fi        ▾ ]  │  ← only with 2+ sources
│ [ Hide window ]                  │
│ ──────────────────────────────── │
│ Wireless                         │
│   Jon's iPad          Forget     │
│   Pair an iPad…                  │
│ ──────────────────────────────── │
│ ☐ Keep window on top  …          │
└──────────────────────────────────┘
```

### Mac: pairing window

```
┌──────── Pair an iPad ────────┐
│                              │
│        ▓▓▓▓▓▓▓▓▓▓▓▓          │
│        ▓  QR code  ▓         │
│        ▓▓▓▓▓▓▓▓▓▓▓▓          │
│                              │
│  Open SharePad on your iPad  │
│  and scan this code.         │
│                              │
│  K7QM · 4XRT · 9WPA · …      │
│  Expires in 4:52             │
│                              │
│  Waiting for your iPad…      │
└──────────────────────────────┘
```

### Mac: what's new (after updating to the wireless release)

```
┌──────────── What's new in SharePad ────────────┐
│                                                │
│   Draw without the cable                       │
│   Your iPad can now share over Wi-Fi with the  │
│   free SharePad app from the App Store. Pair   │
│   once, then open it and draw.                 │
│                                                │
│   Pair an iPad… shows a code to scan with      │
│   your iPad's camera. It gets the iPad app     │
│   and pairs in one go.                         │
│                                                │
│   The cable still works as before.             │
│                                                │
│              [ Not now ]  [ Pair an iPad… ]    │
└────────────────────────────────────────────────┘
```

Rules:

- **Our code, not Sparkle's.** Sparkle shows release notes before an update and
  has no hook after the relaunch. On launch, `AppModel` compares the bundle
  version with `Preferences.lastSeenVersion`; a pure, tested function decides
  whether to show (`(lastSeen, current, featureReleases) → Bool`).
- **Only for releases marked as features** in a small in-code list. Bug-fix
  releases never show it.
- **Never on a fresh install.** A fresh install is one with no `firstLaunchDate`
  (recorded since 1.1); it gets the normal first run and the version is recorded
  silently. A missing `lastSeenVersion` alone does not mean a new user: every
  install from before this window existed has none, and those are exactly the
  people it is for, so they see it. (Built in W5a, 2026-10-02.)
- **Never mid-call.** If the share window is up at launch (an update installed
  while plugged in), the window waits until the share window closes. A share that
  ends by accident (cable pulled, Wi-Fi dropped) is likely mid-call, so it also
  waits out the lost-share notice before showing.
- **Shown once.** Either button, Esc or the close button marks it seen. It is
  excluded from screen sharing like every non-feed window. The record only moves
  forward: a downgrade leaves the newer version in place, so going back up never
  shows it twice.
- **No code until asked.** What's new shows no QR: a pairing code starts the
  listener, which raises the Local Network prompt (#277). **Pair an iPad…**
  opens the normal pairing window, which makes its own live code (§6), so
  scanning it gets the app and pairs in one go. Once an iPad is paired, it says
  "Paired with" that iPad instead.

### Signposting between the two apps

| From | Where | What it says |
|---|---|---|
| Mac | What's new window | **Pair an iPad…**, which opens the pairing window and its QR (above) |
| Mac | Popover, "Wireless" section, nothing paired | "Draw on your iPad without the cable." + **Pair an iPad…** |
| Mac | Pairing window | The same QR; a line under it: "No iPad app yet? Scanning this with the Camera app takes you to it." |
| Web | `sharepad.co/pair` (no app installed) | "Get SharePad for iPad" with the App Store badge, then "Back on your Mac, scan the code again." The page never reads the `#` part |
| iPad | First-run pairing, step 0 | "You also need SharePad on your Mac: sharepad.co" as plain text |
| iPad | Pairing screen, under the steps | "Each time SharePad connects to your Mac, your iPad asks to record the screen. Tap Allow." (§11, item 2) |
| Web | `sharepad.co/pair` (app installed or not) | The same line about the record prompt |
| iPad | Settings sheet, About | A Help row opening `sharepad.co/help.html`, and the footer "Works with SharePad for Mac, from sharepad.co." as plain text |
| App Store | iPad listing, first line of the description | "Requires SharePad for Mac." |

**iPad wording rules (App Store guidelines 3.1.1 and 3.1.1(a)).** Nothing is
sold or unlocked on the iPad, so it needs no in-app purchase (3.1.1). Outside
the US storefront, the app may not carry calls to action for purchasing
elsewhere (3.1.1(a)). So the iPad app names the Mac app and sharepad.co as plain
text and never says "buy", "free", "trial" or "licence". Two rows in Settings
open the site: Help opens the iPad help page (also the App Store Connect support
address) and Privacy opens the privacy policy, which Apple requires in the app.
The help page shows no price and links to no page that does, and must stay that
way. The review notes explain the companion relationship and include a demo
video.

### Copy rules

- Name the network the way people do: **Wi-Fi**, never "LAN" or "Bonjour".
- Name the Mac and iPad by their device names, never "receiver" or "sender".
- Errors say what happened and what to do, in one line.
- Nothing on the iPad mentions price, trial or licence (decision 3).

## 10. Build plan

Each phase is its own PR and can be verified on its own. Hardware phases are
"done" only when the verify-by line was run with an iPad, in a real call app
(DESIGN.md §11).

| Phase | Deliverable | Verify by |
|---|---|---|
| **W0: Wire and tail** | `Packages/SharePadWire` (versioned handshake, config with canvas rectangle, `requestKeyframe`, `pause`, `resume`); keyframe and send-queue fixes (§8); spike sender and receiver rebuilt on it | Spike method re-run on home Wi-Fi: about one keyframe per 10 s in the CSV, capture-to-decoded median under 30 ms |
| **W1: Mac wireless source** | `FeedSource` protocol; `WirelessReceiver`; reducer with source inputs and `localNetworkDenied`, with tests; share window hosts either layer; thumbnail from decoded frames. Unauthenticated, Debug builds only | Spike sender streams into the real share window; it picks cleanly in Zoom desktop and browser Meet; USB still works unchanged; denying local network on macOS 15 shows the popover fix |
| **W2a: Pairing core** (done) | In `SharePadWire`, no UI: pairing code and QR link; `PairingStore` (Keychain, with an in-memory fake); TLS-PSK link as an option beside the unauthenticated one; `authenticate` proof and `LinkGate`; pure reducers for the Mac pairing window, iPad pairing, the paired list (replace and Forget) and pairing health | Package tests: loopback TLS negotiates ECDHE-PSK; wrong, forgotten and unauthenticated peers fail; an end-to-end loopback pair then reconnect on the new secret; a spent code is refused |
| **W2b: Pairing UI and switch-over** (hardware check passed, bar the traffic capture) | Pairing window with QR and typed code; iPad pairing screen (scan and typed code, universal link) and the "Not paired" pill; Forget on both sides; listener only runs once paired; both apps switched to the TLS link (`specs/wireless-pairing-ui.md`) | An unpaired iPad cannot connect; a capture of the traffic shows no readable stream; Forget on either side stops the next connection; the pairing window does not appear in a Zoom or Meet window share |
| **W3a: iPad app shell** | `Sources/SharePadPad` target: canvas, tool picker, paper menu, connection pill, settings, canvas-rectangle crop, auto start and stop, frames held while a sheet or popover covers the canvas. Streams over the unauthenticated W0 link, Debug builds only; `StreamLink` is the seam W3b fills. GPLv3 with the App Store permission (§11, item 1) | On an iPad, against the spike receiver: toolbar never appears on the Mac; open app streams within 3 s of the Mac being found; backgrounding stops capture |
| **W3b: iPad beta** | TestFlight beta of the paired iPad app (pairing, Forget and the "Not paired" pill moved to W2b) | On two iPad models: everything in W3a over the paired link; an hour on battery without a drop |
| **W4: Lifecycle** | Cable-wins switching, 5 s reconnect hold, Wi-Fi lost-share banner, `pause` while the cable is active, trial meter keyed to the paired iPad | Plugging the cable in mid-share switches with no window flicker; Wi-Fi off for 3 s recovers in place; off for 10 s hides and shows the banner; trial pause covers a wireless feed |
| **W5a: Release prep** | `sharepad.co/pair` page and the universal-link association file (#202); what's-new window with its tested show-once rule; signposting copy (§9); privacy page paragraph; site and marketing copy (#171, with cable and Wi-Fi shown side by side and Apple's App Store badge) | The pair page loads at `sharepad.co/pair`, shows the App Store badge and never reads the `#` part; the association file is served from `/.well-known/` for the iPad app id; updating from 1.2 shows what's new once, a fresh install never shows it, and an update while sharing waits until the share ends; the privacy page keeps its existing promise and adds the wireless paragraph |
| **W5b: Release** | App Store submission (review notes and a demo video, since review needs the Mac app; the notes say the record prompt shows each time SharePad connects to the Mac); the what's-new QR wired to live pairing; Mac release carrying wireless | App approved; a fresh install pairs in under 2 minutes; scanning the pairing QR with the Camera app on an iPad without the app reaches the App Store, and with it opens pairing; scanning the what's-new QR gets the app and pairs in one go; on a busy office network: about one keyframe per 10 s, capture-to-decoded median under 30 ms, p95 under 60 ms and no camera reading over 100 ms in 15 |
| **W6: Whole screen** | Spike first: a Broadcast Upload Extension encoding inside the ~50 MB cap on the largest iPad Pro. On GO, add it as a second capture mode in the iPad app | Spike: steady frame rate, memory under the cap for 30 minutes, glass to glass within the latency bar (§8). Product: drawing in Notes or Procreate streams to the Mac |

**W2b status (2026-10-02):** built; package, Mac and iPad unit tests cover the
listener plan, paired-service ranking, the forget notice, the pairing panel and
paired-list presenters and the iPad pairing state. Both apps now speak only the
TLS-PSK link; the unauthenticated link survives only in `spike/wireless`. Wireless
stayed Debug-only on the Mac until W5 (`specs/wireless-pairing-ui.md`, decision 1),
and ships in every build from 1.3.0 (#192).
**Hardware check (2026-10-03), passed** on an iPad mini in Zoom desktop and browser
Meet: pairing by QR, canvas only in the share window, the pairing window absent
from both pickers, Forget leaving the iPad on **Not paired**, and USB unchanged.
Still open: a packet capture showing no readable stream.

**W3b status (2026-10-03):** built. Internal TestFlight only, since the Mac side
was Debug only until W5 (`specs/distribution.md` §12). The iPad target gained its
app icon, privacy manifest and own version, plus `just pad-archive`,
`just pad-upload` and `just verify-pad`. The private palette lookup (#169) waits
for W5, since internal builds skip beta review. **Hardware check (2026-10-03),
passed** with TestFlight build 20261003.1119 on the iPad mini and an iPad Pro:
everything in W3a over the paired link, and an hour on battery without a drop.
One finding: ReplayKit asks to record each time SharePad connects to the Mac
(§11, item 2), which breaks "open the app and it streams".

**W5b status (2026-10-03):** built. The what's-new window shows the live pairing
code, follows it through pairing to "Paired with <iPad>", and its **Pair an iPad…**
hands the same code to the pairing window. 1.3.0 is marked as the wireless feature
release in every build, now the Debug-only wireless gate has lifted (#192). The
iPad pairing screen carries the record-prompt line.
Hardware check (scanning the
what's-new QR with the Camera app) not yet run.

**W5 submission prep (2026-10-04):** the iPad icon is full bleed, and
`specs/app-store-submission.md` holds the listing copy, review notes, demo video
shot list and App Store Connect steps. Decided (Jon): the private palette lookup
ships as it is (#169), and review gets a demo video plus a Mac build and a
licence key; the Mac build for review is the `review-1.3.0`
GitHub pre-release (a notarised dry run, not offered as an update).

**W1 status (2026-10-02):** built, Debug builds only until 1.3.0 (#192); unit
tests cover the reducer, the local network probe and the wireless paths through `AppModel`. The verify-by
line passed on hardware 2026-10-03 (see W2b status), except denying local network
on macOS 15, which waits for a Mac whose Local Network answer can be spent (W5
office-network check). Left for W4 on purpose: no `pause` to the iPad
while the cable is active; a cable plugged in mid-share swaps straight to the USB
preview, which may still be starting; the source pick is held in memory, not
remembered across launches; the 5 s hold keeps the last frame and says
**Reconnecting…**, but the lost-share banner has no Wi-Fi variant yet.

### W4: Lifecycle (decided 2026-10-03)

Two PRs. **W4a** is Mac only; **W4b** crosses into `SharePadWire` and the iPad app.

**W4a**

- **The cable wins only once it shows frames.** `AppState.activeFeed` used to hand
  the window to a cable that was merely plugged in, so it swapped to a USB preview
  that was still starting. Now a Wi-Fi feed that is receiving keeps the window
  while the cable is starting; the cable takes over once it is running. A cable
  whose retries run out is `failed` and never takes the window. The window may
  resize on the switch when the canvas crop and the iPad screen differ in shape.
  Picking the cable in the popover also waits for its first frame, so the picker
  shows Wi-Fi for a moment; that beats a blank share window.
- **A Wi-Fi pick lasts until the app quits.** Decision 3 below: the cable always
  wins after a relaunch, so the pick is not persisted.
- **The lost-share banner names the source.** `shareLost` carries the feed that was
  lost, and the popover shows a Wi-Fi icon and wording for a wireless loss.
- **Trial time carries across a source switch.** When the window stays up and the
  feed changes, the new feed's budget is the smaller of its own and what the old
  one had left, so plugging in and out cannot reset the 5 minutes (decision 1).
  The Mac cannot tell whether the cable and Wi-Fi are the same iPad, so a second
  iPad taking over also inherits the shorter budget; a switch can only shorten
  it. Switching while the window is hidden carries nothing, which caps one iPad at
  two budgets, one per source.

**W4b**

- **`pause` while the cable or the trial overlay is up.** The Mac sends `pause` when
  the wireless feed is not the hosted one, or the trial overlay covers it, and
  `resume` when that ends. A paused feed stops counting as receiving, so a USB
  restart cannot flip the window back to stale Wi-Fi. On pause the Wi-Fi layer is
  flushed; on resume the iPad sends a keyframe (decision 2). A *failed* USB restart
  hands the window to the paused Wi-Fi feed, which resumes; a later successful
  restart hands it back to the cable (#227).
- **A dead link is noticed in about 4 s, if it is idle.** TCP keepalive gets an
  interval and a count. It misses a stall with frames in flight, so a Mac `ping`
  heartbeat is specced in `specs/wireless-liveness.md` (#158).

**Decisions (Jon, 2026-10-03)**

1. One trial budget across a source switch: carry the remaining time over.
2. Pulling the cable while Wi-Fi is paused: flush the old picture, then a fresh
   keyframe. A moment of black, never an old drawing.
3. After a relaunch the cable always wins; the Wi-Fi pick is not remembered.
4. The trial pause sends `pause` to the iPad, so its pill's wording is true.
5. `pause` carries why: cable or trial. The pill says "Sharing over the cable to
   {Mac}" for the cable and keeps "Paused on {Mac}" for the trial. The reason is
   an optional trailing byte, not a protocol bump, because every build so far
   accepts only version 1 and would refuse a peer announcing 2. A missing or
   unknown byte reads as unspecified, so either side can be the older build.
   When the cable holds the window and the trial overlay is up, the reason is
   cable.

**W4b status (2026-10-03):** built, Debug only until 1.3.0 (#192); hardware
check deferred to Jon's end-to-end pass. `AppState.wirelessPause` decides the pause: Wi-Fi stays
active while no usable cable could hold the window, so a Wi-Fi only connect is
never paused and resumed on the way in. Deferred ([#181](https://github.com/jonyardley/SharePad/issues/181)): while the trial overlay pauses
a Wi-Fi share the popover reads "Connecting to … over Wi-Fi…", since a paused
feed is not receiving. Keepalive can't see a stall with frames in flight, so the
Mac `ping` heartbeat is specced in `specs/wireless-liveness.md` (#158).

## 11. Open questions

1. ~~**Licence for the iPad source.**~~ **Decided (2026-10-02): GPLv3 plus an
   App Store additional permission** (GPLv3 §7) on the iPad target and
   `SharePadWire`. The code stays open source, matching the Mac app, and the
   added permission lets the App Store build ship under Apple's usage rules.
   Contributions are taken under the same terms, so the permission covers them.
   Lands with W3.
2. **ReplayKit consent prompt frequency.** **Measured in W3b (2026-10-03): it
   asks on every open**, so "open the app and it streams" does not hold with
   in-app capture. Capture, and so the prompt, starts only once a paired Mac's
   link is up, so in practice it asks each time SharePad connects to the Mac.
   Within one open, the app holds capture for 10 s after the link drops so a
   Wi-Fi blip does not restart it (30 s once the iPad half of
   `specs/wireless-liveness.md` ships, its decision 6). **Decision 1a (Jon, 2026-10-03):** spike
   rendering the app's own canvas into pixel buffers for the existing encoder,
   in place of ReplayKit (`specs/canvas-render-spike.md`). **NO-GO
   (2026-10-03):** the snapshot stuttered on the 2020 iPad Pro and the spike was
   abandoned. **Decided (Jon, 2026-10-03): ship v1 with the prompt.** It costs
   one tap per connection; the copy says so once, on the iPad pairing screen and
   on `sharepad.co/pair` (§9, Signposting), and the review notes mention it. The
   untried `layer` render and the W6 broadcast picker were passed over: the
   first may hit the same cost, and the second still needs a tap to start.
3. ~~**Forward secrecy mode** of Network.framework's PSK TLS (§6).~~ **Answered
   in W2a (2026-10-02).** Network.framework does external PSKs over **TLS 1.2
   only**: a TLS 1.3-only PSK handshake fails on loopback, matching Apple DTS
   ([forums thread 688508](https://developer.apple.com/forums/thread/688508)).
   Left to its default it negotiates `TLS_PSK_WITH_AES_128_GCM_SHA256` (0x00A8),
   which has **no** forward secrecy. Pinning
   `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (0xCCAC) on both ends works and
   adds an ephemeral ECDH share, so a later leak of the secret does not decrypt
   recorded sessions. Loopback tests (`SecureLinkTests`) assert both facts on every
   run. Measured on macOS 27 with the Xcode 27 SDK; iPadOS runs the same stack but
   is unverified until W3.
4. **Detecting local-network denial on macOS** reliably enough to drive a state.
   **Researched in W1 (2026-10-02), hardware check pending.** Apple's
   [TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
   says there is no API that returns whether a process has local network access
   (FB8711182). Listening for and accepting TCP is *not* gated; registering a
   Bonjour service is. So the listener itself binds, and the denial shows as the
   operation waiting with `kDNSServiceErr_PolicyDenied` (-65570), the check
   TN3179 recommends for Bonjour. `WirelessReceiver` maps a listener `.waiting`
   or `.failed` with that error to `localNetworkDenied` (`LocalNetworkProbe`,
   unit-tested) and clears it on `.ready`. Caveats from TN3179: the system may
   deny the first operation while its alert is still up, so the popover can show
   the denial briefly during the very first prompt; macOS can't reset the choice
   for an app (FB14944392), so retesting needs a VM or a different bundle id;
   macOS 15.0 had local network privacy bugs fixed in 15.1. Whether the listener
   reports the wait on its own state (rather than only failing to advertise) is
   the part only the W1 hardware check confirms.
5. **Does the pairing window stay out of whole-screen shares** on current macOS
   (§6)? Test in W2.
6. **Universal links and the Mac-made QR.** The pairing link has to open the iPad
   app from the Camera app's QR reader. Universal links normally do; confirm in
   W5 on a clean iPad.
7. **Crux shared core: deferred (Jon, 2026-10-02).** Not worth a Rust toolchain
   and an `AppModel` rewrite while both apps are Apple only. Revisit if an
   Android tablet sender or a Windows receiver reaches the roadmap. Meanwhile,
   pairing, reconnect and keyframe rules in `SharePadWire` are written as
   event-in, effect-out reducers so a later port is translation, not redesign.
8. **Export of drawings** from the iPad app: not v1, revisit after launch.
9. **Typed code length. Decided (Jon, 2026-10-02): 24 characters.** The QR and the typed
   code are the same 24-character, 120-bit one-time code, and the code never
   becomes the long-lived key (§6 Flow, step 4). A short code is unsafe even when
   single use: anyone on the network can pose as the Mac to the iPad and test
   guesses offline against the handshake, and 40 bits falls to a GPU inside the 5
   minutes. ECDHE stops a passive recording being used that way, not an active
   attacker. A PAKE (SPAKE2+) would make a short code safe, but there is no public
   one: CryptoKit has none, and Security.framework exports
   `sec_identity_create_client_SPAKE2PLUSV1_identity` and related symbols in its
   `.tbd` with **no public header** in the macOS 27 SDK, so it is private API.
   Alternatives: a 52-character typed code carrying 256 bits (too long to type),
   or a short code (unsafe, as above).
10. **Which id a re-pair replaces. Decided (Jon, 2026-10-02): Keychain UUID.** A random
    UUID made once and kept in the Keychain beside the pairings, with the same
    after-first-unlock, this-device-only, never-synced class (`localDeviceID()`).
    Keychain items survive an app delete on iOS today, but Apple DTS calls that an
    implementation detail, not a promise ([forums thread
    36442](https://developer.apple.com/forums/thread/36442)). Keeping the id and
    the secrets together means they survive or vanish as one: today a reinstall
    keeps the pairing and nothing needs repairing; if Apple ever clears the
    Keychain on delete, the id and the secret go together, the re-pair adds a new
    row and the old one stays until Forget. `identifierForVendor` was ruled out
    (it changes on reinstall when no other app of ours is installed), and matching
    by name was ruled out (names collide and anyone can set one).
