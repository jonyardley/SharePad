# Wi-Fi link liveness

> Spec for [#158](https://github.com/jonyardley/SharePad/issues/158). Touches the
> Wi-Fi feed's lifecycle on both ends, so it waits for go. Builds on
> `specs/wireless-product.md` §5 (Short drops are held, not shown) and §10 (W4b),
> and takes up item 4 of [#181](https://github.com/jonyardley/SharePad/issues/181).

## Problem

If Wi-Fi stalls without the TCP connection erroring (interference, the iPad
walks out of range), the iPad doesn't notice while the stall lasts.

- **The iPad.** Its send queue backs up, so `SenderRules` sits in draining and
  skips every frame. TCP keepalive (`WireParameters.stream`, about 4 s) only
  probes an idle connection, and this one has unacknowledged frames, so it never
  fires. The connection lasts until TCP's retransmit timeout, which can take
  minutes. All that time the iPad says it is live and never redials.
- **The Mac.** It sends almost nothing, so its connection is idle and keepalive
  closes it in about 4 s. The 5 s hold starts, but the iPad is still stuck on its
  dead connection and never redials, so the share ends. When Wi-Fi comes back,
  the iPad's next retransmit meets the Mac's reset and it finally redials. TCP
  backs its retransmits off, so after a long stall that can take a while, and
  the share has already ended on the Mac.

Issue #158 assumed the Mac already pings every second. It doesn't: only the
spike did. The product Mac sends no `ping`, and `WirelessReceiver` ignores
`ping` and `pong`. The iPad answers a `ping` with a `pong` and keeps no timer.

## Approach

Both ends treat about 3 s of silence from the other as a lost link and go down
the path a closed connection already takes, so the screens don't change.

### Mac

- **Ping once a second.** `WirelessReceiver` sends `ping` on the live connection
  every second, paused or not. A Wi-Fi feed paused for the cable or the trial
  still needs its link watched, or unplugging the cable lands on a dead feed.
- **Close a silent link.** If no bytes arrive on the live connection for 3 s,
  the Mac closes it. Bytes, not whole messages: on weak but working Wi-Fi a big
  keyframe can take over 3 s to arrive, and the `pong` waits behind it on the
  same stream. `WireConnection` reads each body in one go today, so it gains a
  progress report (reading bodies in chunks) that the check listens to. Last
  heard belongs to a connection: it starts fresh whenever `ReceiverLink` adopts
  one, including a connection that replaces a half-open one and a standby
  promoted when the hold ends, and bytes on any other connection don't count.
  A close feeds
  `ReceiverLink`'s existing `closed` event, so the window keeps the last frame,
  the popover says **Reconnecting…**, and after 5 s the lost-share banner runs as
  it does today. A paused iPad sends only `pong`s, which is enough.
- The Mac can't ping without this check. Once it pings, its own connection
  always has unacknowledged data, so keepalive stops working on the Mac too, and
  a frozen picture that lasts about 4 s today would last minutes.

### iPad

- `SenderLink` gains two events, `messageReceived(isPing:)` and
  `livenessElapsed(generation:)`, plus an effect
  `scheduleLivenessCheck(generation:after:)`.
- **Armed by the first ping.** Liveness is off on each connection until a
  `ping` arrives on it. Other messages don't arm it, so an iPad talking to a
  1.3.0 Mac, which never pings, never trips it, even when that Mac pauses it.
  It disarms whenever the link leaves `.live` or `.paused`.
- **Once armed, any message resets it.** Arming and each later message bump the
  generation and schedule a check 3 s out, the same pattern as
  `connectTimedOut(attempt:)`. A check acts only while armed and only on the
  current generation. The generation never resets, like `attempt`, and a new
  connection starts disarmed, so a check left over from an earlier connection
  never closes a later one.
- **A timeout has its own branch.** A check whose generation still matches
  returns `[.closeConnection, .stopStreaming]` plus the usual back-off, as
  `connectTimedOut` does. `connectionLost` stays as it is: from `.live` it emits
  no `.closeConnection`, because the connection has already gone.
- **`StreamSender` wires it.** It forwards each message as `messageReceived`,
  runs the timer on its queue, and the existing `.closeConnection` effect
  cancels the stalled `NWConnection`.
- `SenderRules` doesn't change. The draining state clears when the next link
  starts streaming (`linkStarted` resets it).

### Recovery once Wi-Fi returns

The iPad is backing off by then (0.5 s doubling to a 5 s cap) and redials on
its own. After a long outage the wait is longer than the back-off alone: a dial
started just before Wi-Fi returns can sit out its 5 s connect timeout, then
the 5 s back-off, so a reconnect can take about 10 to 12 s from Wi-Fi coming
back. Its hello reaches the Mac, and `ReceiverLink` either adopts it during the
hold or, if the Mac had not yet noticed, closes the old connection as `replaced`
and adopts the new one. Both paths exist and are tested today.

## Key decisions

1. **3 s silence, 1 s pings.** Three missed pings before giving up. That rides
   out the 150 ms stalls every 0.5 s from the W0 measurement and the slow ping
   replies (up to 152 ms) seen there. Both ends notice at about the same time,
   and the iPad redials at 0.5, 1 and 2 s after that, inside the Mac's 5 s
   hold, so a drop of a second or two reads as **Reconnecting…** without
   ending the share.
2. **No protocol change.** `ping` and `pong` have been in version 1 since W0.
   Every iPad build answers them, so a new Mac works with any iPad, and the
   first-ping arming means a new iPad works with any Mac.
3. **Only a ping arms it; once armed, any message counts.** The Mac's
   `requestKeyframe`, `pause` and `resume` are proof of life as much as a ping,
   but only a ping proves the Mac will keep talking.
4. **No new state.** Both ends reuse the closed-connection path, so the popover,
   the hold, the lost-share banner and the iPad pill need no new wording.
5. **Pairing is untouched.** A drop from `.live` moves the link to
   `.backingOff` from a phase that isn't dialling, so `PairedDialCycle` records
   no failed service and `PairingHealth` sees nothing. The tests should pin
   that, along with `StreamSender`'s own pairing code (`dropConnection`,
   `handshakeFailed` and `pairingsChanged` in its private extension): a
   liveness close clears `dialled` and never counts as a failed handshake.
6. **The iPad's capture hold goes from 10 s to 30 s** (`StreamingRules.captureHold`,
   Jon, 2026-12-01). Today the iPad only drops the link once Wi-Fi is back and
   its retransmit meets the Mac's reset, so capture is still running when it
   redials. With a 3 s liveness drop and a 10 s hold, capture would stop about
   13 s into a stall and the presenter would have to tap the ReplayKit prompt
   mid-call. At 30 s, allowing up to about 12 s to redial, a stall of up to
   about 20 s reconnects without a prompt. The cost:
   after a real disconnect the iPad keeps recording for up to 30 s, with
   nothing sent anywhere.
7. **Two pull requests, Mac first** (Jon, 2026-12-01). The Mac half (pings, the
   silence check, chunked reads in `WireConnection`) ships in 1.3.1. The iPad
   half (liveness in `SenderLink` and `StreamSender`, the 30 s hold) ships in the
   next App Store update. Each half is harmless alone: a 1.3.1 Mac with an older
   iPad notices a stall in 3 s rather than 4 s, and the iPad only arms on the
   Mac's pings. The stall is fixed once both are out.

## Tests

- `SenderLink`: no liveness before the first ping, whatever else arrives; a
  check fires only while armed and with the current generation; a stale
  generation does nothing; a check from the previous connection does nothing on
  a new one that hasn't been pinged yet; leaving `.live` or `.paused` disarms; a timeout from `.live` and from
  `.paused` gives close, stop and back-off.
- `StreamingRules`: capture stops 30 s after the link drops, not before.
- `PairedDialCycle`: a liveness drop from `.live` records no outcome.
  `StreamSender`: a liveness close reports no failed handshake.
- Mac: the silence check is a pure rule beside `ReceiverLink` (connection,
  last heard, now, limit) with its own tests; `WirelessReceiver` only runs the
  timer. One test adopts a replacing connection after the old one has been
  silent for 2.5 s and checks the new one isn't closed 0.5 s later; another
  checks bytes on a standby connection don't keep the live one alive.
- `WireConnection`: a body read in chunks reports progress and still decodes to
  the same message.

## Verify by

On hardware, in a real meeting app, sharing over Wi-Fi. A stall here means
Network Link Conditioner on the Mac with a custom 100% loss profile, which
drops packets without failing the connection, or walking the iPad out of
range. Pulling the router's power is no good: it takes 30 to 90 s to boot and
can fail sockets outright, so the silent stall never happens. Steps 5 and 6
check the Mac pull request with today's iPad app; run all six once the iPad
update is out.

1. Start a stall mid-share. Within about 3 s the popover says
   **Reconnecting…** and the window keeps the last frame. The iPad pill leaves
   live.
2. End it after about 2 s. The share resumes without the lost-share banner.
3. Stall for about 15 s, then end it. The lost-share banner shows, then the
   share comes back with no consent prompt on the iPad.
4. Stall for over a minute, then end it. The iPad asks for screen recording
   consent again (capture stopped 30 s after the link dropped); tap it. The Mac
   window recovers within about 12 s of the stall ending, not counting the
   tap.
5. On weak but working Wi-Fi (far from the router, or 2.4 GHz), share a busy
   drawing for a few minutes. The share never drops to **Reconnecting…**.
6. Repeat 1 and 2 with the cable plugged in (Wi-Fi paused), then unplug: the
   window lands on a live Wi-Fi feed, not a frozen one. With a 1.3.0 iPad this
   can fail (see known limits).

## Known limits

- **A 1.3.1 Mac with a paused 1.3.0 iPad.** The Mac's silence check closes its
  end, but the old iPad has no liveness of its own. If a `pong` is in flight
  when the stall starts, the iPad has unacknowledged data, keepalive never
  fires, and it sits on a dead connection until a retransmit meets the Mac's
  reset. Unplugging the cable in that window can land on a dead feed. The iPad
  update closes it.

## Open questions

1. **Are 3 s and 1 s right?** They come from the W0 numbers; nobody has timed a
   real stall yet. A busy office network may need 4 s; the hardware check decides.
