# Call Slot

Take turns, not queues. A local-network "room" where guests line up to meet
someone (e.g. their manager): the **admin** opens a room for the time they're
available, guests join from their own phone or iPad with the time they need,
and the admin calls each one in.

No chat, no calls, no cloud. Guests need no account; admins sign in. Rooms only exist on your Wi-Fi.

## Roles

| | Guest (name only, no sign-in) | Admin (signs in on their device) |
|---|---|---|
| Create a room, set availability | | ✓ |
| Join the queue with the time needed | ✓ | |
| Swap slots with another guest (both agree) | ✓ | |
| Start a meeting / swipe it to complete | | ✓ |
| Plan a tentative next meeting | | ✓ |
| See meeting history (by time; filter by person or room) | ✓ (this room's admin, and their own meetings) | ✓ (everything on the device) |

**Admin login** currently uses one fixed set of credentials built into the
app (temporary, until a proper scheme is decided):

| Username | Password |
|---|---|
| `admin` | `CallSlot@123` |

Admins also enter the name guests will see. To use different credentials,
override them at build time instead of editing code:

```bash
flutter run --dart-define=ADMIN_USERNAME=priya --dart-define=ADMIN_PASSWORD=something-else
```

Five wrong passwords in a row lock admin login for 30 seconds. Anything
compiled into an app can be read out of it, so treat this as a convenience
lock for a trusted office, not real security.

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
  idle in the window is gone.
- **History.** Every completed meeting is saved on the admin's device
  (`MeetingLog`), across rooms and days. Guests fetch it from the host over
  the same WebSocket (`get_history`); other guests' topics are left out.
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
   is offered; when it's full, the queue closes.
3. Guests can trade places: tap someone in line → **Ask to swap slots**. The
   other guest gets a prompt to accept or decline right away, on whatever
   screen they're on (it also stays as a card in the room until answered).
4. The admin taps **Start meeting**. That guest gets a full-screen
   **"You're up!"** with haptics. There's no meeting timer — just who's in.
5. When it's done, the admin **swipes the guest's card right**. It flies into
   **Completed** on every device, the next guest is told they're next, and the
   admin is offered **Next meeting with …?** ("Tomorrow evening · Tue 1 Dec",
   "Next week · w/c Mon 7 Dec", or anything typed). The guest sees it too.
6. Anyone can open **Meeting history** (clock button): a timeline of past
   meetings grouped by day, newest first, that can be narrowed to one person
   or one room, with the planned next meeting. The home screen's **Room
   history** lists the rooms you've had meetings in; tap one for its timeline.
   Guests' own meetings are kept on their device too, so they have a history
   without signing in.

## Project layout

```
lib/
  core/          room_engine.dart (pure queue rules), meeting_log, admin_auth
                 (built-in admin credentials),
                 format, ids
  models/        Member, QueueEntry, SwapRequest, RoomState, RoomEvent,
                 MeetingRecord
  net/           host_session, client_session, discovery, net_utils
  app_controller.dart   roles + admin login, meeting log, current session,
                        turn detection
  theme/         palette (#051F20 → #DAF1DE, turned around for light mode)
                 + type ramp
  core/sounds    chimes for joining a queue and meetings starting/ending
  core/notifications  system notifications while the app is in the background
  core/background_hosting  keeps a hosted room up in the background (Android
                 foreground service in android/…/HostingService.kt)
  ui/widgets/    glass (clear, refracting), liquid background, liquid orb,
                 swipe-to-complete,
                 flight (card flying into "Completed"), island toasts,
                 animated queue, ripples, transitions…
  ui/screens/    welcome (guest / admin login), home (lobby), room,
                 meeting history, "you're up" overlay
  ui/sheets/     create room + availability, join queue, swaps, next meeting,
                 invite, profile…
shaders/        liquid_glass.frag (edge refraction for glass panes)
test/            engine rules, admin login, real host↔guest WebSocket round trips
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
- **Notifications.** There is no server, so notifications come from the app
  itself while it's in the background: your turn, swap requests, your
  meeting ending or its next one being planned, and (for the admin) people
  joining or leaving the queue. iOS suspends apps shortly after they leave the
  screen, after which nothing can arrive; to cover that, a guest waiting in
  line gets one reminder scheduled for about three minutes before their turn.
  Delivery while the app is fully closed would need a push server (APNs/FCM)
  or Apple's Local Push Connectivity entitlement.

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
- **Guest/isolated Wi-Fi** (client isolation) blocks device-to-device traffic
  entirely. Use the normal corporate network.
- **Guest identity is per device** (a random ID + chosen name), and history
  is listed by the name guests give. Guests can't act as the admin, but the
  app is built for a trusted office, not for adversarial use.
- **Glass.** Panes are clear and bend what's behind them near the edges
  (`shaders/liquid_glass.frag`, run as a backdrop filter). Panes on one screen
  share a single backdrop capture; the floating docks add a light frost so
  their text stays readable over cards. This needs Impeller (iOS, and Android
  on most recent devices); elsewhere glass is clear without the bending.
  `integration_test/glass_perf_test.dart` measures frame times.
- **All devices need this version.** The room protocol changed (v2); the
  admin's device turns away older apps with an "Update Call Slot" message.
- `wakelock_plus` is pinned to 1.5.x because 1.6+ requires a newer Flutter SDK
  than 3.38.
- `flutter_local_notifications` is pinned to 22.0.1: 22.1+ needs the Swift
  Package Manager `FlutterFramework` package that only newer Flutter SDKs
  generate, so iOS builds fail on 3.38.
