# RallyTAK

RallyTAK is a team awareness app for Android and iPhone. It shows where the people in your group are on a shared map and lets you exchange chat, map points, routes and shapes with them.

It speaks the Cursor-on-Target (TAK) format, so it works alongside ATAK, WinTAK and iTAK. It can connect through a TAK server, over local WiFi with no server, or over Meshtastic and Beartooth radios where there is no coverage at all.

## Contents

- [What it does](#what-it-does)
- [First steps](#first-steps)
- [Using the app](#using-the-app)
- [Connecting](#connecting)
- [Admin lock: sending preferences to the app](#admin-lock-sending-preferences-to-the-app)
  - [On the phone](#1-admin-lock-on-the-phone)
  - [From a QR code](#2-admin-lock-from-a-qr-code)
  - [From a TAK server](#3-admin-lock-from-a-tak-server)
- [Preference reference](#preference-reference)
- [Building from source](#building-from-source)

## What it does

- Shows your position and your team's on the map, with standard military symbols for typed markers.
- Chat with everyone, with a group, or with one person.
- Drop points, draw routes and shapes, and navigate to any of them.
- Connect to one or more TAK servers, including Data Sync missions and data packages.
- Work with no server over local WiFi ("Network mesh").
- Work with no network at all over a Meshtastic or Beartooth radio.
- Download map areas for offline use, or import map files you already have.
- Let an administrator lock settings and limit what a phone may send.

The same guide is built into the app under **Settings → About → How to use RallyTAK**.

## First steps

1. Open **Settings** and set your **Callsign**, **Team** and **Role**. This is how others see you.
2. Allow location when asked, so your position shows on the map and can be shared.
3. Turn on **Keep running in the background** to stay connected with the screen off. On an iPhone this asks for "Always" location access.
4. Connect to something: a TAK server, the Network mesh, or a radio. See [Connecting](#connecting).

**Share my position**, under Position reporting, switches your own reports on or off everywhere at once.

## Using the app

### The map

The buttons down the side of the map are, from the top: maps and offline areas, centre on my position, north up or heading up, add a point, draw a route or shape, select items to send together, and zoom in and out. In landscape they form two columns.

- Tap the centre button to jump to your position and follow it. Dragging the map stops following.
- Tap anything on the map to open its details.

The bar along the bottom has five tabs: **Map**, **Team**, **Chat**, **More** and **Settings**. **More** holds what is used most after the first three: Channels, Data Sync, TAK servers, Data packages, importing a file, and maps and image overlays.

### Sending several items at once

1. Tap **Select items to send together** on the map.
2. Tap each marker, route or shape to pick it, or tap the loop button and draw a loop around a group. Another button picks everything in view.
3. Tap **Send** and choose **Send to everyone**, **Send to chosen contacts** or **Make a data package**.

Sending to chosen contacts works for people heard through a TAK server or on the local network. Someone heard only by radio cannot be singled out.

### KML, KMZ and image overlays

**More → Import a file** takes a `.kml` or `.kmz` file (and data packages).

- **Points, lines and areas** appear on the map as items of yours that nobody else has been sent. Share them like any other item.
- **Ground overlays** (pictures laid over the map, such as a site plan) appear as image overlays. Switch each one on or off from the layers button on the map. **More → Maps and image overlays** sets how see-through each one is and removes it.

A KML or KMZ file inside a data package or a Data Sync mission is handled the same way. Importing the same file again replaces what it brought in the first time. An overlay whose picture is on the web, not inside the file, is not brought in; a KMZ carries its pictures with it. At most 2000 items are taken from one file and very long lines are simplified.

### Points

1. Tap **Add a point**, then tap the map. Pressing and holding the map does the same.
2. Give it a name and choose what kind of point it is.
3. Choose **Drop only** to keep it on your own map, or **Drop & share** to send it to everyone you are connected to. **Navigate only** and **Share & navigate** also start guiding you to it.

A point you kept to yourself can be sent later: tap it and choose **Share**. Deleting a point you shared removes it for everyone.

### Routes and shapes

1. Tap **Draw a route or shape** and pick what to draw.
2. Tap the map to add each point.
3. Tap **Done**, give it a name, then **Save & share**.

### Navigating

Tap a marker or a teammate and choose **Navigate** (for a route, **Follow route**). A bar on the map shows distance and direction. Close the bar to stop.

### Team and chat

- The **Team** tab lists everyone you can currently see.
- Tap a person and choose **Show on map** or **Message**.
- The **Chat** tab holds your conversations: everyone, groups, and one-to-one.

### Offline maps

- **Save the area in view:** tap the maps button, choose **Download the area in view**, set the zoom range and tap **Download**.
- **Import map files:** ATAK map sources (`.xml`), MBTiles, ATAK and MOBAC SQLite, RMaps and OsmAnd SQLite, and GeoPackage.
- **Add a tile server:** Settings → Map sources and offline maps → **Add tile server by URL**.

OpenStreetMap's public servers do not allow saving large areas. Use another map source for big downloads.

### Leaving the app (Android)

The back button on the main screen, and **Exit RallyTAK** at the bottom of Settings, both ask before closing. Exiting stops position sharing and disconnects servers and radios. An iPhone does not let an app close itself, so there is no exit option there.

## Connecting

### TAK server

Go to **More → TAK servers** (also under Settings). There are four ways to add one:

| Method | When to use it |
|---|---|
| **Import data package** | Your admin gave you a `.zip` with the connection and certificates. |
| **Scan a sign-in QR code** | Your admin shows you an ATAK enrollment QR code. |
| **Sign in with username and password** | You were given an account. The server issues this device its own certificate. |
| **Add manually** | You have the address, port and certificate files. |

The enrollment QR code is the same one ATAK scans:

```
tak://com.atakmap.app/enroll?host=<host>&username=<user>&token=<code>
```

#### Servers this phone cannot verify

Many TAK servers use a certificate they signed themselves, or one from a private authority. The phone has no way to check such a certificate, so RallyTAK asks instead of failing:

- **At sign-in**, a prompt shows who the certificate was issued to, who issued it, when it expires and its SHA-256 fingerprint. Choose **Trust and sign in** to continue. Your password is not sent until you do.
- **For a server already in the list** that says it could not be verified, tap **Review the certificate** under it.

Only that exact certificate is trusted. If the server ever shows a different one, the connection stops and you are asked again. After sign-in the connection is also checked against the certificate authority the server hands out. To undo the choice, open the server and tap **Forget**.

This replaces switching on **Accept any server certificate**, which trusts whatever answers. If you have the server's truststore, adding it under **Advanced** is still the strongest option.

#### Channels

**More → Channels** lists your server groups for every connected server, with a switch for each and **All on** / **All off**.

### Data Sync missions

**More → Data Sync** lists the missions on each connected server. Open one and tap **Subscribe** to keep its markers, files and log up to date on this device.

### Data packages

**More → Data packages** imports, makes and sends packages of map items and files. Server settings inside a package are only used when you import the file yourself or fetch it from your own server, never from a package someone sent you.

**Send** lists every contact a package can reach and says how: through a TAK server, or straight to their device over local WiFi. Sending straight to a device needs no server. It needs **Network mesh** turned on and both devices on the same network; the other device (RallyTAK, ATAK, WinTAK or iTAK) fetches the file from yours, so keep the app open until the package shows as received.

When a package will not send or a server will not connect, **Settings → Diagnostic log** lists what the app asked each server and what came back. It can be copied to send to whoever is helping. It is kept only while the app is open.

### Network mesh (no server)

Join the same WiFi network as the others and turn on **Settings → Network mesh**. Anyone on that network running ATAK, WinTAK, iTAK or RallyTAK appears on the map. Some public and guest networks block this kind of traffic.

### Meshtastic radio

1. Go to **Settings → Meshtastic radio**.
2. Choose how the radio is attached (Bluetooth, WiFi, or USB on Android) and pick it.
3. Check **Region and channels**. Everyone must be on the same region and channel.

**Keep the radio's device role on Client**, or use the same role on every radio. A radio in a TAK role changes messages in a way radios in other roles do not undo. RallyTAK warns you when it sees one.

### Beartooth radio

Close the Beartooth app first, since the radio talks to one app at a time. Then go to **Settings → Beartooth radio** and pick your radio.

## Admin lock: sending preferences to the app

An administrator can set intervals and lock down what a phone may do. There are three ways to deliver that, and they can be combined.

| Method | Reaches | Can the user undo it? |
|---|---|---|
| [On the phone](#1-admin-lock-on-the-phone) | One phone, set up by hand | Only with the admin passcode |
| [QR code](#2-admin-lock-from-a-qr-code) | Any phone that scans it | Only with the admin passcode |
| [TAK server](#3-admin-lock-from-a-tak-server) | Every phone that connects to the server | No. It lapses 24 hours after the phone last heard from the server |

### What can be locked

| Lock | Effect |
|---|---|
| **Lock position reporting** | "Share my position", the reporting intervals, "Stale after" and the GPS interval cannot be changed. |
| **Stop sharing points** | Points can still be dropped on the phone's own map, but are not sent. |
| **Stop sharing routes and shapes** | They can still be drawn on the phone's own map, but are not sent. |
| **Stop sending chat** | Messages from others can still be read. |

With either kind of sharing stopped, the phone also cannot send or post data packages, since those can carry map items. An item whose kind is stopped cannot be added to a Data Sync mission either.

### Limits to know about

- **The locks bind RallyTAK only.** Someone on ATAK or another client on the same server or mesh is not restricted.
- **The locks are enforced by the app.** Removing and reinstalling the app clears an on-phone or QR lock. They stop casual changes, not a determined user.
- **A server can only lock phones that connect to it.** A phone that is only ever on a radio or WiFi mesh never receives a server's settings.

### 1. Admin lock on the phone

1. Set the intervals the way you want them.
2. Go to **Settings → Admin lock** and choose a passcode of at least 4 characters.
3. Switch on what to lock.
4. Hand the phone over.

To change or remove the lock, open **Admin lock** again and enter the passcode. Keep a note of it: without it the only way out is to reinstall the app.

### 2. Admin lock from a QR code

On the phone, go to **Settings → Scan a settings QR code**. The scanner under TAK servers accepts the same codes. The phone lists what the code will change and asks before applying it.

The code is a link in the form ATAK uses. Settings are numbered from 1 and read until the first missing number:

```
tak://com.atakmap.app/preference?key1=<key>&type1=<type>&value1=<value>&key2=<key>&type2=<type>&value2=<value>
```

`type` is accepted for compatibility with ATAK and is otherwise ignored. Values must be URL-encoded (a space is `%20`). Unknown keys are ignored, so a code written for ATAK still scans.

**Example: set identity and intervals**

```
tak://com.atakmap.app/preference?key1=locationCallsign&type1=string&value1=ALPHA%201&key2=locationTeam&type2=string&value2=Blue&key3=serverIntervalSec&type3=int&value3=30&key4=meshtasticIntervalSec&type4=int&value4=300
```

**Example: lock a phone to position only**

```
tak://com.atakmap.app/preference?key1=serverIntervalSec&type1=int&value1=60&key2=lockReporting&type2=boolean&value2=true&key3=blockMarkerSharing&type3=boolean&value3=true&key4=blockShapeSharing&type4=boolean&value4=true&key5=blockChat&type5=boolean&value5=true&key6=adminPasscode&type6=string&value6=CHANGE-ME
```

Paste the link into any QR code generator to make the code.

**Rules for locks in a QR code**

- A code can only lock a phone if it carries `adminPasscode`, or the phone already has a passcode. Otherwise the locks in the code are skipped and the phone says so.
- A phone that already has a passcode asks for it before a code may change its locks, or change reporting settings that are locked.
- A code cannot override a lock set by a server.
- Anyone who decodes the QR code can read the passcode in it. Do not leave a locking code where the locked users can photograph it.

### 3. Admin lock from a TAK server

RallyTAK asks each TLS server for its connection-time device profile every time it connects, and once an hour while connected. Whatever the profile says about RallyTAK is applied.

**On the server**

1. In the TAK Server admin pages, create a **device profile**.
2. Tick **apply on connect**.
3. Choose the groups it applies to.
4. Attach a preference file such as `rallytak.pref` (any name ending in `.pref`):

```xml
<?xml version='1.0' standalone='yes'?>
<preferences>
  <preference version="1" name="com.rallytak.app_preferences">
    <entry key="lockReporting" class="class java.lang.Boolean">true</entry>
    <entry key="blockMarkerSharing" class="class java.lang.Boolean">true</entry>
    <entry key="blockShapeSharing" class="class java.lang.Boolean">true</entry>
    <entry key="blockChat" class="class java.lang.Boolean">false</entry>
    <entry key="serverIntervalSec" class="class java.lang.Integer">30</entry>
    <entry key="meshSaIntervalSec" class="class java.lang.Integer">30</entry>
    <entry key="meshtasticIntervalSec" class="class java.lang.Integer">300</entry>
    <entry key="staleSec" class="class java.lang.Integer">600</entry>
  </preference>
</preferences>
```

Only the block named `com.rallytak.app_preferences` is read for locks. Any key left out is left alone on the phone.

**On the phone**

- The intervals are applied and the locks are switched on at the next connect.
- Locks from a server show in **Settings → Admin lock** as "Set by" that server, with the time they lapse. They cannot be switched off on the phone, even with the passcode.
- A server lock lapses **24 hours** after the phone last got an answer from that server. Each connect, and each hourly check, renews it. Removing the server from the phone does not lift the lock early.
- If the server stops sending a RallyTAK block, the lock is lifted at the next connect.

**Profiles written for ATAK**

A profile with a `com.atakmap.app_preferences` block that sets `dispatchLocationCotInterval` or `locationReportingInterval` also sets RallyTAK's TAK server interval, unless the RallyTAK block sets `serverIntervalSec` itself.

RallyTAK fetches the profile from the server's API port (8443 by default, set per server as **Channels (API) port**) using the same client certificate as the streaming connection.

## Preference reference

Yes/no values accept `true`, `1`, `yes`, `on` and `false`, `0`, `no`, `off`.

| Key | Type | Allowed | QR code | Server profile | Meaning |
|---|---|---|---|---|---|
| `callsign` or `locationCallsign` | text | | Yes | No | Callsign |
| `team` or `locationTeam` | text | See below | Yes | No | Team colour |
| `broadcastPosition` | yes/no | | Yes | Yes | Share my position |
| `serverIntervalSec` | seconds | 1–3600 | Yes | Yes | How often position goes to TAK servers |
| `dispatchLocationCotInterval`, `locationReportingInterval` | seconds | 1–3600 | Yes | Yes (ATAK block) | ATAK's names for the server interval |
| `meshSaIntervalSec` | seconds | 1–3600 | Yes | Yes | How often position goes out on local WiFi |
| `meshtasticIntervalSec` | seconds | 15–3600 | Yes | Yes | How often position goes out over Meshtastic |
| `staleSec` | seconds | 30–86400 | Yes | Yes | How long others treat the last position as current |
| `gpsIntervalSec` | seconds | 1–300 | Yes | Yes | How often the phone samples its position |
| `lockReporting` | yes/no | | Yes | Yes | Lock position reporting |
| `blockMarkerSharing` | yes/no | | Yes | Yes | Stop sharing points |
| `blockShapeSharing` | yes/no | | Yes | Yes | Stop sharing routes and shapes |
| `blockChat` | yes/no | | Yes | Yes | Stop sending chat |
| `adminPasscode` | text | 4+ characters | Yes | No | Sets the on-phone admin passcode |

A number outside the allowed range is pulled to the nearest limit.

Team colours: White, Yellow, Orange, Magenta, Red, Maroon, Purple, Dark Blue, Blue, Cyan, Teal, Green, Dark Green, Brown.

## Building from source

RallyTAK is a Flutter app. The Dart package is named `tandemtak` for historical reasons; the app and its id are `RallyTAK` and `com.rallytak.app`.

```bash
flutter pub get
flutter test
```

**Android**

```bash
flutter build apk --debug
```

The APK is left in `build/app/outputs/flutter-apk/` as `RallyTAK-<version>-debug.apk`. For a signed release, open the `android` folder in Android Studio and use **Build → Generate Signed App Bundle / APK**.

**iPhone** (on a Mac with Xcode and CocoaPods)

```bash
flutter build ios
```

Then open `ios/Runner.xcworkspace` in Xcode and use **Product → Archive**.

The Network mesh on an iPhone needs Apple's Multicast Networking entitlement on the developer account.

The Bluetooth library, `flutter_blue_plus`, is free for personal and nonprofit use only. A commercial release needs its paid licence.
