# Elyir Home Hub apps

The phone apps for [Elyir Home Hub](https://hub.elyir.com). Each one is a native shell around the Houses app at
`houses.elyir.app`. The house's own panel comes from the house and never from the app, so a house never runs a
panel older than its hub, and an app update never waits on a review to reach one.

What the shells owe the page, and why they are shells, is decided in the hub's repository:
[`docs/apps.md`](https://github.com/elyir-labs/home-hub/blob/development/docs/apps.md). In short:

- The app opens `https://houses.elyir.app/?shell=ios&store=US` (`shell=android` on Android), with the storefront
  as two letters, or with no `store` when it cannot tell. The page decides what the stores allow from that
  (`design/store-app/`, C).
- Anything opened toward somewhere other than the Houses app (paying, a help page) goes to the system browser.
  Paying never happens inside the app.
- On a phone that keeps its own side column (the iPhone Duo), the app says where it is as `window.shellColumn` and a
  `shell:column` event, so the page can put its bar in it (iOS: `ios/Houses/Column.swift`). The iOS app is built
  with Xcode 27.1 or later: built with an older SDK, iOS keeps the app out of that column altogether.
- Nothing here draws a house. If a screen of the house needs changing, it changes in the hub's repository.

## The widget

One widget, decided on 20 October 2026 in the hub's `design/widget/`: the small size says how a house is (its name,
its weather, and the line Houses says for it, in the lamp when something needs a look), and the medium size adds
Bedtime and Everything off. A tap on either button runs it on the house; a tap anywhere else opens that house in
the app. Each widget is set to one house when it is added, and starts on the house last opened. iOS:
`ios/HousesWidget/`, with what it says worked out in `ios/Shared/` and tested in `ios/HousesTests/WidgetTests.swift`.

It asks the house itself and never a server of ours, which takes three things from the Houses app and the house:

- **The list.** Inside the app the Houses app posts `{type: 'houses:list', houses: [{id, name, origin, lan, token}]}`
  to `window.webkit.messageHandlers.houses` when it loads and whenever the list changes, and
  `{type: 'houses:opened', id}` when a house is opened. Only the Houses app's own page is believed (its main frame,
  on its own host). The list, with each house's pass, is kept in a keychain group the app and the widget share; a
  house the list no longer has is forgotten, with its last glance.
- **The glance.** `GET {base}/glance` with `Authorization: Bearer <token>` answers
  `{name, temp, sky, said: [one or two lines], needs, count, at}`. The base is `https://<lan>` when `/alive` answers
  there within a second and a half, else the house's own address: the Houses app's rule. Asked about every quarter
  of an hour; when the house does not answer, the widget shows the last glance and how old it is.
- **The two words.** `POST {base}/home/intent/asleep` (Bedtime) and `/home/intent/away` (Everything off), with the
  same pass. Until its next refresh the widget then says the panel's own words, or that it couldn't reach the house.

A tap opens `houses://open/<id>`, and the app opens `https://houses.elyir.app/?shell=ios&store=US&open=<id>`.

## Notifications (iOS)

A house's notifications reach the store app through a sender Elyir runs, and the sender only ever carries sealed
ones (decided 19 October 2026 in the hub's `docs/apps.md`). The phone makes a key once and keeps it in the keychain
group it shares with its extensions; a house seals each notification to it the way web push does (RFC 8291,
aes128gcm). What Apple delivers says only *One of your houses needs a look*; `ios/HousesNotify/`, a notification
service extension, opens it on the phone, titles it with the phone's own name for the house and says what the house
said. If anything is wrong it leaves the plain line. A tap opens that house
(`https://houses.elyir.app/?shell=ios&store=US&open=<label>`).

- **The page asks** `{type: 'houses:push-identity'}` on the same `houses` handler, from its own main frame only. The
  app asks the person, registers with Apple, and answers with an event, `houses:push-identity`, whose `detail` is
  `{kind: "apns", token, env: "sandbox" | "production", p256dh, auth}`, or `{denied: true}`, or `{error}`.
  `{type: 'houses:push-off'}` is answered with `houses:push-off`, `{ok: true}`; the houses are told by the page.
- **What arrives** is `{"aps": {"alert": {...}, "mutable-content": 1, "thread-id": <house>}, "h": <label>, "s": <sealed, base64url>}`,
  and the sealed part is `{id, class, text, subject, house, label, at, tag}`.

The simulator gets a real sandbox token, but `xcrun simctl push` hands a notification straight to the home screen
without running the service extension, so on a simulator it shows the plain line; the opening is tested in
`ios/HousesTests/PushTests.swift`, including against a body sealed by Python's `http_ece`. A real phone needs the
team's Push Notifications and Time Sensitive Notifications capabilities on `com.elyir.home` (with the App Group and
keychain group for `com.elyir.home.notify`), and the sender needs Elyir's APNs key, which is not configured yet.

## Setting up a hub (iOS)

Decided on 18 December 2026 in the hub's `design/app-setup/` (A with B's press): Elyir Home finds a new hub by
itself and gives it the house's Wi-Fi over Bluetooth, while the phone stays on its own Wi-Fi. The Houses app draws
every screen and does the handshake with the code on the hub's label; **the app carries bytes and never knows what
they say**, so a fix to the setup never waits on review. The contract is the hub's `docs/apps.md`, *Setting up a hub
from the app*. iOS: `ios/Houses/NearbyShell.swift`, with its rules in `ios/Houses/Nearby.swift` and tested in
`ios/HousesTests/NearbyTests.swift`.

- **Looking.** `{type: 'nearby:look'}` on the same `houses` handler, from the Houses app's own main frame only. The
  first look is what asks the person for Bluetooth. The app looks for the hub's setup service
  (`6e1f0001-4c2b-4f61-9a3e-6c7970686f6e`) and for `_home-hub._tcp` on this Wi-Fi, and answers `houses:nearby`
  `{found: [...]}` whenever a hub comes or goes or its signal moves, until `{type: 'nearby:stop'}`. A hub is
  `{id, name, via: 'bluetooth', rssi}` or `{id, name, via: 'wifi', host, port, done}`, where `done` is `setup_done`
  from `http://host:port/setup/status`, asked by the app with a two-second limit and no redirects, or `null`. That is
  the only path the app ever asks. Bluetooth refused is `{denied: 'bluetooth'}` and Bluetooth off `{off: true}`; hubs
  on this Wi-Fi are still listed after either.
- **A link.** `{type: 'nearby:connect', id}` opens one: `houses:nearby-link` `{id, state: 'open', mtu}`. The `mtu` is
  what one write can carry plus three (iOS's own limit for a write without response), so a piece the page cuts to
  `mtu - 3` always goes as one write. `{type: 'nearby:write', id, data}` (base64 of one piece) writes it with
  response, one at a time and in order; each notification from the hub is `houses:nearby-data` `{id, data}`, in
  order. `{type: 'nearby:close', id}` and anything that ends a link answer `{id, state: 'closed', why}`, where `why` is
  `asked`, `lost`, `failed` (it never connected), `write` (a write failed or was too long), `no-service`, `off`
  (Bluetooth went off) or `unknown` (no such hub).
- **The hub's own Wi-Fi**, the way without Bluetooth: `{type: 'nearby:join-wifi', ssid, password}` joins it with
  `NEHotspotConfiguration`, once (`joinOnce`), and answers `houses:nearby-wifi` `{joined: true}`, `{denied: true}`
  when the person says no, or `{error}`. The app leaves it on `nearby:stop`, or when the page is loaded again.

The simulator has no Bluetooth (it answers `{off: true}`) and can't join a Wi-Fi, but it does find `_home-hub._tcp`
on the Mac's network, so `dns-sd -R "Elyir Hub TEST" _home-hub._tcp local 5198` beside a server answering
`/setup/status` shows the Wi-Fi half working. A real phone needs the team's Hotspot Configuration capability on
`com.elyir.home`.

| | |
|---|---|
| `ios/` | Swift, iOS 17 and later, with the widget, notifications and setting up a hub. `open ios/Houses.xcodeproj` |
| `android/` | Kotlin, Android 8 and later. See below |

Both start with J, drawn by the app from `startup.json` (`tools/startup.sh <hub checkout>` copies it from the hub's
`startup/sequence.json` into both apps).

## Android

A Gradle project started from the hub's wall kiosk (`kiosk/` there), with JDK 17 or later and the Android SDK:

```sh
cd android
export ANDROID_HOME=~/Library/Android/sdk
./gradlew test assembleDebug lint
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

A debug build can be pointed at the Houses app's dev server, which the emulator reaches as `10.0.2.2`, the way the
iOS scheme's `-houses` argument does it. It is kept until it is cleared with `-e houses ""`, and is read when the app
starts, so `adb shell am force-stop com.elyir.home` first if it is already running:

```sh
adb shell am start -n com.elyir.home/app.elyir.houses.Houses -e houses http://10.0.2.2:5174/
```

Only a debug build may use plain http, and only to `10.0.2.2` and `localhost`. The page's camera needs a secure
page, so for reading a code on an emulator use `adb reverse tcp:5174 tcp:5174` and `http://localhost:5174/`.

### The widget

The same widget as iOS (`design/widget/` in the hub's repository, decided 20 October 2026), saying the same things
in the same cases: the small size is how a house is, and the medium adds Bedtime and Everything off. The launcher's
picker lists both sizes; either one made wide enough becomes the medium. When one is added and there is more than
one house, it asks which, starting on the house last opened. A tap on a button runs it on the house; a tap anywhere
else opens `?shell=android&open=<id>` on that house.

- The Houses app hands over its list with `window.HousesShell.postMessage(JSON.stringify({type: 'houses:list',
  houses: [...]}))` and `{type: 'houses:opened', id}`, through a web message listener that only the Houses app's own
  origin is given and only its main frame is heard on. A web view too old for that gets no bridge, and the widget
  there says "Open Houses to add your house." The list is kept sealed with a key the Android Keystore holds; a house
  the list no longer has is forgotten, with its last glance.
- It asks each house about every quarter of an hour with WorkManager, at `https://<lan>` when `/alive` answers there
  within a second and a half, else at the house's own address. When the house does not answer it shows the last
  glance and how old it is, or the name and "Can’t reach it right now".
- What it says is worked out in `Glance.kt`, free of Android, and tested in `WidgetTest.kt` with the same cases as
  `ios/HousesTests/WidgetTests.swift`. The layouts are `res/layout/widget_small.xml` and `widget_medium.xml`; the
  picker shows them as they are, with a sample house.

### Setting up a hub

A new hub is found and given the house's Wi-Fi from inside the app (`design/app-setup/` in the hub's repository, A with
B's press, decided 18 December 2026; the contract is `docs/apps.md`, "Setting up a hub from the app"). The Houses app
draws every screen and does the handshake with the hub itself; a web view has no Bluetooth, so the shell only carries
bytes, on the same `HousesShell` listener as the widget's list, heard from the Houses app's own main frame only.

- `{type: 'nearby:look'}` asks for Bluetooth the first time (Android 12 and later: nearby devices, marked as never
  used for location; before 12, location), scans for hubs advertising the setup service, and looks for
  `_home-hub._tcp` on this Wi-Fi. The page hears `houses:nearby` `{found: [...]}` as the list changes, or
  `{denied: 'bluetooth'}` or `{off: true}`, until `nearby:stop`. A hub on the Wi-Fi is asked `GET /setup/status`
  over a plain socket to its address, two seconds at most, and that is the only plain http the app ever sends.
- `nearby:connect`, `nearby:write` and `nearby:close` keep one link to a hub: the largest MTU it will take,
  notifications on its outbox, and each piece written with a response, one at a time, in order. Every notification
  goes to the page as `houses:nearby-data`, base64, in order; the link's `houses:nearby-link` says `open` with the
  MTU, or `closed` with why (`asked`, `lost`, `failed`, `not-a-hub`, `write`, `denied`, `off`).
- `nearby:join-wifi` asks Android to join the hub's own Wi-Fi (Android 10 and later) and binds the app to it until
  `nearby:stop`, answering `houses:nearby-wifi` `{joined: true}`, `{denied: true}` or `{error}`.

What is checked without a phone is in `Nearby.kt`, tested in `NearbyTest.kt`; the radio and the network are
`NearbyShell.kt`. An emulator has no Bluetooth to scan with, so the Bluetooth half only runs on a real phone beside a
hub waiting to be set up.

Licensed under Apache-2.0 (`LICENSE`). The names and icons are not (`NOTICE`).

## TestFlight

`.github/workflows/testflight.yml`, run by hand from the Actions tab, archives the iOS app with Xcode 27 and uploads it
to TestFlight, numbering each build by the run. Before its first run it needs:

- the app record for `com.elyir.home` in App Store Connect;
- an App Store Connect API key with the App Manager role or above, given as the repository secrets `ASC_KEY_ID`,
  `ASC_ISSUER_ID` and `ASC_KEY_P8` (the .p8 file's text), and the team as `APPLE_TEAM_ID`.

Signing is automatic: with the key, Xcode makes the distribution certificate and the profiles for the app, the widget
and the notification extension itself, including their App Group and keychain group.

## On your own phone, without the Developer Program

The **Houses Personal** scheme builds the app for a free Apple Account's Personal Team, as `com.elyir.home.dev`, so it
can be put on a phone from Xcode before there is a paid membership.

1. Add any Apple Account in Xcode > Settings > Accounts.
2. Run `ios/personal.sh`. It finds that account's Personal Team and writes it to `ios/Personal/Team.xcconfig`, which is
   never committed. If it can't find one, pass the team ID: `ios/personal.sh ABCDE12345`.
3. On the phone, turn on Settings > Privacy & Security > Developer Mode and connect it to the Mac.
4. In Xcode choose the Houses Personal scheme and the phone, then Run. The first time, trust the developer on the phone
   under Settings > General > VPN & Device Management.

A Personal Team can't sign push notifications, time-sensitive alerts, joining a Wi-Fi from the app, or App Groups, so
this build leaves them out (`ios/Personal/*.entitlements`): no notices arrive, setting up a hub can't join its Wi-Fi,
and the widget doesn't see the houses. Everything else, the layout included, is the real app. The app stops opening
after seven days; Run again renews it. The app and its two extensions take all three of the apps a free account can
have on a phone at once.
