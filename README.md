# Call Slot

Take turns, not queues. A local-network "room" where teammates line up to talk
to someone (e.g. your manager): everyone joins from their own phone or iPad,
says roughly how long they need, and gets called in when it's their turn.

No chat, no calls, no accounts, no cloud. Rooms only exist on your Wi-Fi.

## How it works

```
 Host device (creates the room)                  Guests on the same Wi-Fi
┌──────────────────────────────┐   Bonjour      ┌──────────────────────┐
│ HostSession                  │  _callslot._tcp│ DiscoveryService     │
│  ├─ RoomEngine (queue rules) │ ─────────────▶ │  finds rooms, polls  │
│  ├─ HTTP  GET /info          │ ◀───────────── │  /info for live card │
│  └─ WebSocket /ws            │ ◀────────────▶ │ ClientSession        │
└──────────────────────────────┘   JSON state   └──────────────────────┘
```

- **The device that creates a room hosts it.** It runs a tiny HTTP + WebSocket
  server (port 47820, or a random port if busy) and advertises it with
  Bonjour/mDNS, so it shows up automatically in teammates' lobbies.
- **Local-only by design.** The host rejects any connection that doesn't come
  from a private address (10/8, 172.16/12, 192.168/16, link-local, loopback).
- **The host is the source of truth.** Guests send actions (`join`, `start`,
  `finish`, `move`, `extend`, `edit`, `leave`) and the host broadcasts the full
  room state to everyone. Timers use the host's clock with offset correction,
  so countdowns match on every device.
- **Resilient.** Guests reconnect automatically. The host saves the room to
  disk and can resume it after an app restart (the lobby shows a "Resume" card).
- **Fallback.** If mDNS is blocked on your network, use "Join by address" (the
  link button) with the IP shown under the host's *Invite* menu.

## The flow

1. Everyone opens the app and picks a name + avatar.
2. Someone taps **Create a room** ("1:1s with Priya", meeting "Priya").
3. Teammates see it under **Rooms nearby**, tap in, and **Join the queue** with
   an estimate (5–60 min presets or ±5 steps) and an optional topic.
4. The front person taps **I'm in** → a live liquid timer starts for everyone.
5. When done, they **press and hold** the finish button. The next person gets
   a full-screen **"You're up!"** with haptics, and everyone gets a toast.
6. ETAs update continuously; running over pushes everyone back. People can
   add time, let the next person go first, or leave. The host can reorder,
   start/end sessions, or remove people.

## Project layout

```
lib/
  core/          room_engine.dart (pure queue logic), format, ids
  models/        Member, QueueEntry, RoomState, RoomEvent
  net/           host_session, client_session, discovery, net_utils
  app_controller.dart   profile, current session, turn detection
  theme/         palette (#051F20 → #DAF1DE) + type ramp
  ui/widgets/    glass, liquid background, liquid orb, hold-to-confirm,
                 island toasts, animated queue, ripples, transitions…
  ui/screens/    onboarding, home (lobby), room, "you're up" overlay
  ui/sheets/     create room, join queue, actions, invite, profile…
test/            engine rules + a real host↔guest WebSocket round trip
integration_test/ two-device tour (host on one device, guest on another)
```

## Running

```bash
flutter pub get
flutter run                      # any iOS / Android device or simulator
flutter test                     # unit + loopback networking tests
```

Two-device end-to-end tour (e.g. an iPhone and an iPad simulator):

```bash
flutter test integration_test/guest_tour_test.dart -d <ipad-id> &
flutter test integration_test/host_tour_test.dart  -d <iphone-id>
```

## Things to know for office use

- **Keep the host's app open.** iOS suspends background apps, so the room
  pauses while the host app is in the background (guests see "reconnecting"
  and recover automatically). The host's screen is kept awake while hosting.
  An iPad on the manager's desk makes a great permanent host.
- **First launch on iOS asks for Local Network permission**; it must be allowed.
- **Guest/isolated Wi-Fi** (client isolation) blocks device-to-device traffic
  entirely. Use the normal corporate network.
- **Identity is per device** (a random ID + chosen name). It's built for a
  trusted office, not for adversarial use.
- `wakelock_plus` is pinned to 1.5.x because 1.6+ requires a newer Flutter SDK
  than 3.38.
