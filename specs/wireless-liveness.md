# Wi-Fi link liveness

> Spec for [#158](https://github.com/jonyardley/SharePad/issues/158). Touches the
> Wi-Fi feed's lifecycle on both ends, so it waits for go. Builds on
> `specs/wireless-product.md` §5 (Short drops are held, not shown) and §10 (W4b),
> and takes up item 4 of [#181](https://github.com/jonyardley/SharePad/issues/181).

## Problem

If Wi-Fi stalls without the TCP connection erroring (the router drops out, the
iPad walks out of range), the iPad doesn't notice for minutes.

- **The iPad.** Its send queue backs up, so `SenderRules` sits in draining and
  skips every frame. TCP keepalive (`WireParameters.stream`, about 4 s) only
  probes an idle connection, and this one has unacknowledged frames, so it never
  fires. The connection lasts until TCP's retransmit timeout, which can take
  minutes. All that time the iPad says it is live and never redials.
- **The Mac.** It sends almost nothing, so its connection is idle and keepalive
  closes it in about 4 s. The 5 s hold starts, but the iPad is still stuck on its
  dead connection and never redials, so the share ends. When Wi-Fi comes back,
  nothing reconnects until the iPad's TCP gives up, minutes later.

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
  progress report (reading bodies in chunks) that the check listens to. That feeds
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
- **Once armed, any message resets it.** In `.live` and `.paused`, each message
  from the Mac bumps the generation and schedules a check 3 s out, the same
  pattern as `connectTimedOut(attempt:)`. The generation never resets, like
  `attempt`, so a check left over from an earlier connection can't match a
  later one.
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

The iPad is backing off by then (0.5 s doubling to 5 s) and redials on its
own. Its hello reaches the Mac, and `ReceiverLink` either adopts it during the
hold or, if the Mac had not yet noticed, closes the old connection as `replaced`
and adopts the new one. Both paths exist and are tested today.

## Key decisions

1. **3 s silence, 1 s pings.** Three missed pings before giving up. That rides
   out the 150 ms stalls every 0.5 s from the W0 measurement and the slow ping
   replies (up to 152 ms) seen there. Both ends notice at about the same time,
   and the iPad's first redial comes 0.5 s later, well inside the Mac's 5 s
   hold, so a short drop reads as **Reconnecting…** without ending the share.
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
   Jon, 2026-12-01). Today a stall of 10 to 60 s that recovers never drops the
   link on the iPad, so capture keeps running and nobody is asked for consent.
   With a 3 s liveness drop and a 10 s hold, capture would stop about 13 s into
   a stall and the presenter would have to tap the ReplayKit prompt mid-call.
   At 30 s, a stall of up to about 33 s reconnects without a prompt. The cost:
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
  check fires only with a matching generation; a stale generation does nothing,
  including one from the previous connection; a timeout from `.live` and from
  `.paused` gives close, stop and back-off.
- `StreamingRules`: capture stops 30 s after the link drops, not before.
- `PairedDialCycle`: a liveness drop from `.live` records no outcome.
  `StreamSender`: a liveness close reports no failed handshake.
- Mac: the silence check is a pure rule beside `ReceiverLink` (last heard, now,
  limit) with its own tests; `WirelessReceiver` only runs the timer.
- `WireConnection`: a body read in chunks reports progress and still decodes to
  the same message.

## Verify by

On hardware, in a real meeting app, sharing over Wi-Fi. Steps 5 and 6 check the
Mac pull request with today's iPad app; run all six once the iPad update is out.

1. Pull the router's power mid-share. Within about 3 s the popover says
   **Reconnecting…** and the window keeps the last frame. The iPad pill leaves
   live.
2. Restore it within a few seconds. The share resumes without the lost-share
   banner.
3. Pull it for about 20 s, then restore it. The share comes back with no
   consent prompt on the iPad.
4. Pull it again for over a minute, then restore it. The iPad asks for screen
   recording consent again (capture stopped 30 s after the link dropped); tap
   it. The Mac window recovers within about 8 s of restoring the router, not
   counting the tap.
5. On weak but working Wi-Fi (far from the router, or 2.4 GHz), share a busy
   drawing for a few minutes. The share never drops to **Reconnecting…**.
6. Repeat 1 and 2 with the cable plugged in (Wi-Fi paused), then unplug: the
   window lands on a live Wi-Fi feed, not a frozen one.

## Open questions

1. **Are 3 s and 1 s right?** They come from the W0 numbers; nobody has timed a
   real stall yet. A busy office network may need 4 s; the hardware check decides.
