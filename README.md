# Call Slot

Take turns, not queues. A local-network "room" where guests line up to meet
someone (e.g. their manager): the **admin** opens a room for the time they're
available, guests join from their own phone or iPad with the time they need,
and the admin calls each one in.

No chat, no calls, no cloud. Guests need no account; admins sign in. Rooms
live on the admin's device: guests see one as soon as they're near it (over
Bluetooth) or on the same Wi-Fi.

## Roles

| | Guest (name only, no sign-in) | Admin (signs in on their device) |
|---|---|---|
| Create a room, set availability | | ✓ |
| Join the queue with the time needed | ✓ | |
| Swap slots with another guest (both agree) | ✓ | |
| Queue full? Ask someone in line for their slot (they agree) | ✓ | |
| Start a meeting / swipe it to complete | | ✓ |
| Plan a tentative next meeting | | ✓ |
| See meeting history (by time; filter by person, room, period, how it went; export CSV) | Only their own meetings | ✓ (everything on the device) |
| See the day's meetings on a timeline | | ✓ |

**Admin login** currently uses one fixed set of credentials built into the
app (temporary, until a proper scheme is decided):

| Username | Password |
|---|---|
| `admin` | `CallSlot@123` |

There's one sign-in screen for everyone, with no guest/admin switch: a name,
then the admin username and password. Guests leave those two empty; an admin
fills them in, and their name is the one guests see. To use different
credentials, override them at build time instead of editing code:

```bash
flutter run --dart-define=ADMIN_USERNAME=priya --dart-define=ADMIN_PASSWORD=something-else
```

Five wrong passwords in a row lock admin login for 30 seconds. Anything
compiled into an app can be read out of it, so treat this as a convenience
lock for a trusted office, not real security.

## How it works

```
 Host device (creates the room)                  Guests nearby / on the same Wi-Fi
┌──────────────────────────────┐   Bonjour      ┌──────────────────────┐
│ HostSession                  │  _callslot._tcp│ DiscoveryService     │
│  ├─ RoomEngine (queue rules) │ ─────────────▶ │  finds rooms, polls  │
│  ├─ HTTP  GET /info          │ ◀───────────── │  /info for live card │
│  ├─ WebSocket /ws            │ ◀────────────▶ │ ClientSession        │
│  └─ BleRoomHost (Bluetooth)  │   advertise,   │  (Wi-Fi first,       │
│      info / to-guest /       │ ◀────────────▶ │   Bluetooth if Wi-Fi │
│      to-host characteristics │   same JSON    │   doesn't answer)    │
└──────────────────────────────┘                └──────────────────────┘
```

- **The device that creates a room hosts it.** It runs a tiny HTTP + WebSocket
  server (port 47820, or a random port if busy) and advertises it with
  Bonjour/mDNS, so it shows up automatically in teammates' lobbies.
- **Bluetooth: rooms nearby, no shared network needed.** The host also
  advertises the room over Bluetooth Low Energy (`lib/net/ble/`). A guest's
  lobby scans for it, so the room appears as soon as they're within range
  (roughly 10 m indoors), on any Wi-Fi or none, with a rough distance
  ("Very close", "Nearby"). The room's details are one Bluetooth read away.
  Joining tries Wi-Fi first and, if it hasn't answered within 1.5 s, the
  same room protocol over Bluetooth: each JSON message is deflated and cut
  into packet-sized chunks (`ble_wire.dart`); a newer room state replaces
  one not yet sent. Location-based visibility (GPS) would need a server to
  share the admin's position, so Bluetooth proximity is used instead.
- **Local-only by design.** The host rejects any connection that doesn't come
  from a private address (10/8, 172.16/12, 192.168/16, link-local, loopback).
- **The admin's device is the host and the source of truth.** Guests send
  actions (`join`, `edit`, `leave`, `move`, `swap_request`, `swap_respond`,
  `swap_cancel`) and the host applies them with the room rules in
  `RoomEngine`, then broadcasts the full room state to everyone. Admin-only
  actions (`start`, `finish`, `set_next`, `set_window`) are enforced there too,
  and a guest can never claim the admin's identity. Times use the host's clock
  with offset correction, so ETAs match on every device.
- **Availability caps the queue.** A room has a window ("from 3:00 PM for 2
  hours"). The queue — the meeting in progress plus everyone waiting — must
  fit before the window ends, so joining (or asking for more time) is refused
  once it's full. Meetings that end early free time up; time the admin spends
  idle in the window is gone. A start time can't be in the past: the picker
  offers now or later (any day in the next week), and the host refuses an
  earlier one (a window already under way keeps its start).
- **Time's up.** When the window ends while a meeting is going on or anyone
  is waiting, the host announces it once (`time_up`). The admin, the guest in
  the meeting and everyone waiting get a chime, three firm haptic taps, a
  system notification with sound (in the foreground too) and a banner.
  Devices that go to the background schedule that notification for the end
  of the window, so it arrives even if the app is suspended.
- **Taking over a slot.** When the queue is full, a guest outside it can ask
  someone in line for their slot, with the time they need (up to that slot
  plus any free time). If they agree, the asker takes their place and they
  leave the queue.
- **History.** Every completed meeting is saved on the admin's device
  (`MeetingLog`), across rooms and days, and stays there: it's never sent to
  guests (the host refuses `get_history`). So is every room the admin opens
  (`RoomLog`), so a room no one joined is still in the history once it
  closes. Each guest's device keeps a history of only that guest's own
  meetings.
- **Resilient.** Guests reconnect automatically. The host saves the room to
  disk and can resume it after an app restart (the lobby shows a "Resume" card).
- **Fallback.** If mDNS is blocked on your network, use "Join by address" (the
  link button) with the IP shown under the host's *Invite* menu.

## The flow

1. The admin signs in and taps **Create a room** ("1:1s with Priya"), saying
   when they're available for meetings (from now or a set time) and for how
   long. "Who are people meeting?" starts as the admin's name. Rooms are
   remembered under **Your rooms** on the admin's home screen: next time,
   **Open** brings the room back with its details filled in, so only the
   available time needs choosing.
2. Guests enter just their name, see the room under **Rooms nearby**, and
   **Join the queue** with the time they need (5–60 min presets or ±5 steps)
   and an optional topic. Only what still fits in the admin's available time
   is offered; when it's full, the queue closes — but a guest can tap
   **Ask** (or anyone in line) to ask for that person's slot.
3. Guests can trade places: tap someone in line → **Ask to swap slots**. The
   other guest gets a prompt to accept or decline right away, on whatever
   screen they're on (it also stays as a card in the room until answered).
4. The room screen leads with the admin's **available time**, then (admin
   only) the **timeline**: the available time runs left to right, each guest
   who has met the admin has a row, and each meeting is a bar from when it
   started to when it ended (warm where it ran past what was asked for, a
   faint ghost for time asked for but not used; the meeting in progress
   grows live, and a line marks now). Beyond four guests the rows scroll
   within the chart, newest at the bottom. Tap a row for its numbers. The admin taps **Start meeting · Ana** in
   the dock. That guest gets a full-screen **"You're up!"** with haptics.
5. When it's done, the admin **swipes the meeting card in the dock right**.
   It flies into **Completed** on every device, the next guest is told
   they're next, and the
   admin is offered **Next meeting with …?** ("Tomorrow evening · Tue 1 Dec",
   "Next week · w/c Mon 7 Dec", or anything typed). The guest sees it too.
6. The admin opens **Meeting history** (clock button): a timeline of past
   meetings grouped by day, newest first, that can be narrowed to one person
   or one room, with the planned next meeting. **Filter** narrows it by
   period (today, last 7/30 days, or picked dates), by how meetings went
   (ran over, finished early, next meeting planned) and sets the order;
   **Export CSV** shares exactly what's shown as a spreadsheet-ready file. The home screen's **Room
   history** lists the rooms you've had meetings in, and rooms you opened that
   no one joined ("No one joined · 2:00 – 2:45 PM"); tap one for its timeline.
   Guests never see the admin's history or the timeline; their own
   meetings are kept on their device, so from the lobby they have a history
   of just those, without signing in.

## Project layout

```
lib/
  core/          room_engine.dart (pure queue rules), meeting_log, room_log, admin_auth
                 (built-in admin credentials), history_export (filters, CSV),
                 format, ids
  models/        Member, QueueEntry, SwapRequest, RoomState, RoomEvent,
                 MeetingRecord, RoomRecord
  net/           host_session, client_session, discovery, net_utils,
                 room_link (Wi-Fi or Bluetooth connection), ble/ (Bluetooth
                 host, central, wire format)
  app_controller.dart   roles + admin login, meeting log, current session,
                        turn detection
  theme/         palette (#051F20 → #DAF1DE, turned around for light mode)
                 + type ramp
  core/sounds    chimes for joining a queue and meetings starting/ending
  core/notifications  system notifications while the app is in the background
  core/background_hosting  keeps a hosted room up in the background (Android
                 foreground service in android/…/HostingService.kt)
  ui/widgets/    glass (clear, refracting), liquid background, liquid orb,
                 swipe-to-complete, time chart (meetings timeline),
                 flight (card flying into "Completed"), island toasts,
                 animated queue, ripples, transitions…
  ui/screens/    welcome (one sign-in: name, optional admin login), home (lobby), room,
                 meeting history, "you're up" overlay
  ui/sheets/     create room + availability, join queue, swaps, next meeting,
                 invite, profile…
shaders/        liquid_glass_paint.frag (edge refraction for glass on the
                 page), liquid_glass_glow.frag (rim light for floating glass)
test/            engine rules, admin login, real host↔guest WebSocket round trips,
                 the room over Bluetooth framing, history filters and CSV
integration_test/ admin and guest tours (one device each, bots for the rest)
```

## Running

```bash
flutter pub get
flutter run                      # any iOS / Android device or simulator
flutter test                     # unit + loopback networking tests
```

End-to-end tours on a simulator. Each drives one role in the real app and
plays everyone else with bots over real WebSockets; `CAPS_DIR` collects a PNG
of each step (the app's own tmp folder is gone once `flutter test` exits):

```bash
flutter test integration_test/host_tour_test.dart  -d <device-id> --dart-define=CAPS_DIR=$PWD/caps
flutter test integration_test/guest_tour_test.dart -d <device-id> --dart-define=CAPS_DIR=$PWD/caps
```

## Things to know for office use

- **Light and dark.** By default the app follows the phone's appearance and
  switches live with it; **Appearance** in the profile sheet (tap your avatar)
  can also pin it to Light or Dark, remembered on the device. Colours are roles, not hues: `Palette.ink` is the background end of
  the ramp and `Palette.mint` the foreground end in either mode, read when
  widgets build and paint (so they aren't `const`).
- **Sounds.** Short chimes (`assets/sounds`, synthesized) play when you join
  a queue (and, for the admin, when anyone does) and when your meeting starts
  or ends. They follow the ring/silent switch and can be turned off under
  your profile.
- **Notifications.** Room notifications come from the app itself, not a
  server, while it's in the background: your turn, swap requests, your
  meeting ending or its next one being planned, and (for the admin) people
  joining or leaving the queue. iOS suspends apps shortly after they leave the
  screen, after which nothing can arrive; to cover that, a guest waiting in
  line gets one reminder scheduled for about three minutes before their turn.
  Delivery while the app is fully closed would need a push server (APNs/FCM)
  or Apple's Local Push Connectivity entitlement.
- **Room alerts.** When an admin opens a room, others hear about it even with
  the app closed (Android), unless they muted that admin or turned Room alerts
  off in their profile. Two ways, one alert per room whichever comes first:
  over **Bluetooth** to phones nearby (`RoomWatch`), and by **push** to phones
  on the same Wi-Fi (`Push`, `RoomPushService`). The push goes through Firebase
  Cloud Messaging (project `callslot-e25d3`, free Spark plan), sent by a small
  Cloudflare Worker in `push-server/` (free plan) that tells networks apart by
  their public internet address. A Wi-Fi with several internet lines has
  several addresses, so each phone keeps up to 4 per Wi-Fi, and phones that
  meet in a room on the same Wi-Fi pass theirs to each other (`WifiTopics`:
  the room's `/info` and the guest's hello, never over Bluetooth). The Worker
  remembers which phones (by Firebase Installation ID) listen on which
  network, in a Cloudflare D1 database (free), and sends each one the alert
  directly: that arrives in a second or two. It also sends to the network's
  FCM topic as a backup, which can take a minute. Changing
  it: `cd push-server`, `npm test`,
  `npx wrangler deploy`; its secrets live in Cloudflare only (see
  `push-server/wrangler.toml`). A new table goes in `migrations/`, applied
  with `npx wrangler d1 migrations apply call-slot-alerts --remote`.

- **The room in the background.** On **Android**, an open room keeps running
  while the admin's app is in the background or the screen is off: a
  foreground service (`HostingService`, with an ongoing "… is open"
  notification) keeps the process, CPU and Wi-Fi awake until the room
  closes, so guests can still find and join it. Swiping the app away from
  Recents closes the room (it can be resumed from the lobby). Some phone
  makers' battery savers kill even foreground services; if rooms drop on such
  a phone, set Call Slot's battery use to "Unrestricted".
  On **iOS** the room still pauses while the admin's app is in the background
  (guests see "reconnecting" and recover automatically), and the admin is
  reminded to keep the app open. The screen is kept awake while hosting. An
  iPad on the manager's desk makes a great permanent host.
- **First launch on iOS asks for Local Network permission**; it must be allowed.
- **Bluetooth permission.** The lobby asks for Bluetooth (iOS) or "Nearby
  devices" (Android 12+; location on Android 11 and older) to see rooms
  nearby; hosting asks too, to advertise the room. Without it everything
  still works over Wi-Fi, and the lobby offers a shortcut to Settings.
  Bluetooth can't be tested in the simulators — use real devices. iOS uses
  the `bluetooth-central` / `bluetooth-peripheral` background modes, so a
  guest connected over Bluetooth keeps getting room updates (and alerts)
  while the app is in the background; App Review asks why, so say so.
- **Guest/isolated Wi-Fi** (client isolation) blocks device-to-device traffic
  entirely. Use the normal corporate network.
- **Guest identity is per device** (a random ID + chosen name), and history
  is listed by the name guests give. Guests can't act as the admin, but the
  app is built for a trusted office, not for adversarial use.
- **Glass, and keeping it smooth on phones.** Panes are clear and bend
  what's behind them near the edges. Reading the screen back to bend it (a
  backdrop filter) costs a phone's GPU several milliseconds per pane, so:
  - The background's soft layers (gradient, orbs, vignette) are drawn once
    per tick into a half-resolution image (`LiquidBackdropImage`) and scaled
    up; only the rising droplets are drawn at full resolution. Drawn directly
    they covered the screen seven times over every frame.
  - Panes resting on the page bend that image in their rim
    (`shaders/liquid_glass_paint.frag`), droplets included, as plain paint.
  - The floating docks read the screen back once, to frost what scrolls under
    them, and add the light gathering in their rim
    (`shaders/liquid_glass_glow.frag`).

  On a mid-range Android phone at 120 Hz this took the room screen from
  ~13 ms of GPU time per frame (~29 ms once the phone warmed up) to ~5 ms.
  To check on a device, build with `--dart-define=FRAME_STATS=true` (profile
  mode) and watch the `FRAMES` lines in the log;
  `integration_test/glass_perf_test.dart` measures scripted scenarios.
- **All devices need this version.** The room protocol changed (v3: slot
  takeovers, the time's-up alert, Bluetooth); the admin's device turns away
  older apps with an "Update Call Slot" message.
- `wakelock_plus` is pinned to 1.5.x because 1.6+ requires a newer Flutter SDK
  than 3.38.
- `share_plus` is held at 12.x: 13.x pulls `win32` 6, which forces
  `wakelock_plus` 1.6+ (see above).
- `flutter_local_notifications` is pinned to 22.0.1: 22.1+ needs the Swift
  Package Manager `FlutterFramework` package that only newer Flutter SDKs
  generate, so iOS builds fail on 3.38.
