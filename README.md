# Google TV Remote (HaxeUI 3 + heaps + HashLink)

A desktop remote control for Google TV / Android TV devices. Talks the native
Android TV Remote protocol v2 directly (no ADB, no cloud) — the same protocol
the official Google TV phone app uses.

## How it works

Google TVs listen on two TLS ports:

- **6467 — pairing.** A one-time handshake where the TV shows a 6-character
  code. Client and TV prove they saw the same code by exchanging a SHA-256
  hash of both certificates' RSA public keys plus the code. After that the TV
  trusts your client certificate forever.
- **6466 — control.** A persistent connection (authenticated by that same
  client certificate) carrying varint-length-prefixed protobuf messages: a
  configure handshake, keepalive pings, key injections, app-launch deep links,
  and volume state updates from the TV.

Both message schemas are implemented by hand in `src/tv/Protobuf.hx` (the
subset is tiny), matching the community-documented `.proto` files from
[louis49/androidtv-remote](https://github.com/louis49/androidtv-remote).

## Project layout

```
build-hl.hxml            HashLink build config
build-hl-android.hxml    Android (HL/C via heaps-android) build config
build-android-widgets.hxml  Android on native widgets (haxeui3's android-widgets, JVM)
android-widgets/module.xml  Embeds res/ for that build only
assets/main-view.xml     HaxeUI 3 layout and styles (compiled in at build time)
src/Main.hx              App entry point
src/tv/NativeCrypto.hx   Key/cert generation in-process (no openssl)
src/ui/MainView.hx       UI logic; polls events from the protocol threads
src/tv/Protobuf.hx       Minimal protobuf writer/reader + varint framing
src/tv/PairingSession.hx Pairing protocol (port 6467)
src/tv/RemoteSession.hx  Control protocol (port 6466)
src/tv/CertStore.hx      Client cert generation, TV cert fetch, DER parsing
src/tv/Settings.hx       Remembers paired TVs (settings.json)
src/tv/Discovery.hx      mDNS scan for TVs (_androidtvremote2._tcp.local)
src/tv/KeyCode.hx        Android keycodes
src/tv/EventBus.hx       Thread-safe queue: protocol threads -> UI thread
src/tv/TlsSocket.hx      TLS with our client cert: sys.ssl on HL, javax.net.ssl on the JVM
src/tv/Udp.hx            UDP for discovery: sys.net.UdpSocket on HL, DatagramSocket on the JVM
src/tv/JvmCrypto.hx      JVM key/cert generation (Java signs, Der.hx lays out the X.509)
src/tv/JavaxSsl.hx       Externs for javax.net.ssl, which Haxe won't read from android.jar
src/tv/Platform.hx       Android differences: app data folder, Wi-Fi multicast lock
certs/                   Created at runtime — this is your remote's identity!
```

## Prerequisites

- **Haxe 4.3+** and **HashLink 1.13+** (needs `ssl.hdll`, included in the
  official HashLink distribution)
- **OpenSSL CLI** (used to generate the client certificate and to fetch the
  TV's certificate). The app looks for it in this order: the `OPENSSL_PATH`
  environment variable, a bundled copy in `tools/` (next to the executable
  or under the working directory), your PATH, then common Windows install
  locations including Git for Windows
  (`C:\Program Files\Git\usr\bin\openssl.exe`).
  If none is found, install one: `winget install ShiningLight.OpenSSL.Light`.

### Bundling OpenSSL with the app

To ship the app without requiring users to install anything, drop OpenSSL
into a `tools/` folder next to the executable:

```
GoogleTvRemote/
├── bin/GoogleTvRemote.hl
└── tools/
    ├── openssl.exe
    ├── libcrypto-3-x64.dll
    └── libssl-3-x64.dll
```

Copy those three files from an OpenSSL for Windows install (e.g. the
ShiningLight one, from `C:\Program Files\OpenSSL-Win64\bin`). OpenSSL 3.x is
Apache-2.0 licensed, so redistributing the binaries is fine — include its
LICENSE file alongside. Note: Git for Windows' openssl.exe is NOT suitable
for bundling (it depends on msys DLLs); use a standalone Windows build.
- Haxe libraries:

```
haxelib install heaps
haxelib install hlsdl
haxelib git xml https://github.com/core-haxe/xml
haxelib git promises https://github.com/core-haxe/promises
haxelib git observable https://github.com/hoseyjoe/observable
```

- **haxeui3**, the rewrite of haxeui-core, and its Heaps backend. Neither is on
  haxelib; point two `haxelib dev` entries into a checkout of it:

```
haxelib dev haxeui3-core  <checkout>/core/haxeui-core
haxelib dev haxeui3-heaps <checkout>/core/backends/haxeui-heaps
```

## Build & run

```
haxe build-hl.hxml
hl bin/GoogleTvRemote.hl
```

Run from the project root — the app creates and reads `certs/` relative to the
working directory.

### Android

```
haxe build-hl-android.hxml
```

Needs the Android SDK + NDK (26.x) and a JDK; `bin/android-heaps/local.properties`
points at the SDK. The hxml generates HashLink C, hands it to heaps-android's
gradle shell, and then runs `assembleDebug`, `installDebug` and launches the
app — so a build with no phone attached still produces
`bin/android-heaps/app/build/outputs/apk/debug/app-debug.apk`, it just reports
failure at the install step. If `adb devices` says `unauthorized`, unlock the
phone and accept the USB debugging prompt.

**Size, keyboard and fonts are haxeui3's.** The layout in
`assets/main-view.xml` is written in units, and the Heaps backend decides what
a unit is: one pixel on the desktop, and on a phone the display's short edge
over 360, so a phone is 360 units wide whatever its resolution. The desktop
window opens at 360x780, so it shows the phone's layout. The backend also
raises the soft keyboard when a text field takes the focus and moves the UI
clear of it, and draws text in its own distance-field Roboto, which stays sharp
under the phone's zoom. Naming the `heaps-android` library in the build is what
turns the phone half on, so it is only in `build-hl-android.hxml`.

The remote sits in a scroll view. With the connection panel collapsed it is
about 610 units tall, which fits every phone; with the panel, the found-TVs
list and the pairing row all open it is about 810, and a shorter phone scrolls
it. A scroll view whose content fits does not drag, so a press on a button is
never taken for the start of a scroll.

To look at a build with nobody at the screen, the backend takes a screenshot
and exits:

```
set HAXEUI_HEAPS_SHOT=shot.png
hl bin/GoogleTvRemote.hl
```

**Never spawn a process on Android.** `sys.io.Process` does not fail there, it
*wedges* — the child never execs, the read on its stdout never returns, and
because a garbage collection cannot stop a thread parked in a syscall, every
other thread stops with it. The whole app freezes, with no error and no crash.
`CertStore.openssl` and `Discovery.runCommand` both refuse before spawning; see
the comment on the former for the full account.

**Certificates without openssl.** Pairing needs a client certificate — an RSA
identity the TV remembers — and a copy of the TV's certificate to hash. Both
used to come from the `openssl` CLI, which Android cannot run.
`src/tv/NativeCrypto.hx` does them in-process instead, over four primitives
added to HashLink's ssl library (`libs/ssl/ssl.c` in the hashlink checkout):

```
ssl_key_generate_rsa        an RSA private key
ssl_key_write_pem           that key as PEM
ssl_cert_write_self_signed  a self-signed certificate over it, as PEM
ssl_cert_get_der            a certificate's raw DER, which the pairing hash
                            is computed over
```

mbedtls could always do this; nothing had exposed it. The C has two
implementations because mbedtls 4 moved key generation to PSA — the Android
build takes that one, desktop builds take the 3.x one.

**This needs a rebuilt `libhlssl.so`,** because on HL/C an `@:hlNative("?lib")`
is still a link-time dependency — the `?` only degrades gracefully on the
bytecode target. Build it with heaps-android's
`tools/build-hashlink-android.bat` (set `HL_SOURCE` to the hashlink checkout)
and copy `bin/ssl.hdll` over `thirdparty/<abi>/libhlssl.so`. Build ONLY that
target: the current hashlink
source has moved to SDL3, while heaps-android's shell and its vendored
`org.libsdl.app` are SDL2, so a full rebuild would swap the SDL major version
underneath the app.

On a desktop with a stock `ssl.hdll` the primitives are absent,
`NativeCrypto.available()` answers false, and everything falls back to
`openssl` exactly as before.

**Finding the LAN on a phone.** The unicast mDNS sweep needs to know which
/24 to sweep, and every ordinary way of asking is closed on Android: `ip addr`
is a process (which wedges), and `/proc/net/route` is unreadable by an app —
though not by `adb shell`, which is an excellent way to convince yourself it
works when it does not. What is left is the route lookup itself:
`Discovery.localIpsViaSocket` connects a UDP socket to each candidate private
network, which sends nothing and simply asks the kernel which interface would
carry it, then reads the local address back.

It asks about particular networks rather than about the internet on purpose.
The route to 8.8.8.8 is the DEFAULT route, and on a handset that is mobile data
even with Wi-Fi up — on an IPv6-only carrier a 464XLAT stub holding 192.0.0.4,
which is not a LAN address and finds nothing. An emulator has one interface and
never shows the difference, which is why this looked fine there and failed on
a phone.

The ARP-cache sweep still shells out and so never runs on Android; a TV that
answers neither mDNS nor a probe of a known address has to be typed in once.

### Android on native widgets (android-widgets)

```
haxe build-android-widgets.hxml -D haxeui_android_run
```

The same app on haxeui3's android-widgets backend: Android's own buttons and
labels, Haxe's JVM output made into an APK by the SDK's build-tools — no
Gradle, no NDK, no HashLink. It installs as **TV Remote W**
(`com.joewilliamson.tvremote.widgets`), beside the heaps build, with its own
pairing. Needs `ANDROID_HOME`, `JAVA_HOME` and the haxeui3 checkout beside this
one (`../haxeui3-core`); set `ANDROID_SERIAL` when more than one device is
attached.

Haxe has no `sys.ssl` or `UdpSocket` on the JVM, so the protocol code goes
through `TlsSocket` and `Udp`, whose JVM halves are Java's own; the client
certificate is made by `JvmCrypto`. The backend's manifest is generated, so
the build asks for `INTERNET` and the Wi-Fi permissions with
`-D haxeui_android_permissions`. Icons are PNG: the backend cannot draw SVG yet
(haxeui3's TODO.md).

## Usage

1. Press **Scan** to find TVs on your network automatically (or find the IP
   on the TV under Settings → Network & Internet and type it in). Found TVs
   appear in a dropdown; picking one fills the IP field.
2. Press **Pair**. The TV shows a 6-character
   code; type it into the app and press **Submit**. This is needed only once
   per TV (per `certs/` folder).
3. Press **Connect**. The status line shows "Connected" once the TV accepts
   the session, and the volume readout updates live.

**Do not delete `certs/`** — the client certificate in it is the identity the
TV paired with. If you delete it you must pair again.

## Known limitations / notes

- Discovery sends its mDNS query with the QU ("unicast reply") bit because
  Haxe's std lib can't join a multicast group. Most TVs honor it; if yours
  replies multicast-only it won't show up in a scan — type the IP manually.
  Your OS firewall may also prompt to allow the app's network access on the
  first scan.
- No text entry to the TV itself (the IME part of the *protocol* is not
  implemented — this is separate from the phone's own on-screen keyboard,
  which works; see Android above).
- Key presses are sent as SHORT presses; long-press (START_LONG/END_LONG) is
  supported by `RemoteSession.sendKey` but not wired to the UI.
- All socket I/O happens on the session thread: the TLS context is not
  thread-safe, so button presses are queued and flushed by the session thread
  between short (50ms) read timeouts. A key press therefore has up to ~50ms
  of added latency, which is imperceptible in practice.
- The app-shortcut buttons use public deep links (YouTube/Netflix/Prime/
  Disney+); a link only works if the app is installed on the TV.

## Protocol references

- https://github.com/louis49/androidtv-remote (protocol v2, .proto files)
- https://github.com/tronikos/androidtvremote2 (Python implementation)
- Google "Polo" pairing protocol (the original openpolo source describes the
  secret computation)
