# eeper for Apple TV and iPhone

Two native apps, built from one Xcode project. This page starts with the Apple TV app. The
[iPhone and iPad app](#iphone-and-ipad) has its own section below.

The Apple TV app shows an eeper camera full screen on the TV, with the room audio and
picture-in-picture. It also shows when the camera is off because the crib reads empty, with
**Start anyway**.

Apple TV cannot run the eeper web app (tvOS has no web browser or web views), so this is a
small native app. It plays the camera through Apple's own player, using HLS. The picture is a
few seconds behind live, which is the cost of picture-in-picture. For the lowest delay, use
the web app on a phone or computer.

## What you need

- An Apple TV with tvOS 17 or later.
- **Tailscale** on the Apple TV (App Store), signed in to the same tailnet as eeper.
- A Mac with Xcode, and an Apple developer account.
- eeper with the TV access feature (Settings shows a **TV access** card).

## One-time setup on the Mac

Run these from the repository root.

1. Copy the local settings file, then edit it:

   ```bash
   cp apple/Config/Local.xcconfig.example apple/Config/Local.xcconfig
   ```

   Set `EEPER_DEVELOPMENT_TEAM` to your team ID, which Xcode shows under Settings, Accounts.
   Set `EEPER_DEFAULT_HOST` to your eeper address without `https://`.
   Set `EEPER_BUNDLE_ID` to an ID of your own, such as `com.yourname.eeper.tv`. A bundle ID
   belongs to one developer team, and the default one belongs to the eeper author's team.
   For the iPhone app, set `EEPER_IOS_BUNDLE_ID` in the same way, such as
   `com.yourname.eeper`.

2. Put your eeper install's certificate authority into the app:

   ```bash
   mkdir -p apple/EeperTV/Local
   ssh <user>@<eeper-host> 'docker exec eeper-caddy-1 cat /data/caddy/pki/authorities/local/root.crt' > apple/EeperTV/Local/eeper-ca.pem
   ```

   eeper signs its HTTPS certificates with its own CA. The app trusts that CA, and only that
   CA, so nothing has to be installed on the TV. Git ignores both files.

   The iPhone app has its own copy. Put the same file in `apple/EeperPhone/Local/`:

   ```bash
   mkdir -p apple/EeperPhone/Local
   cp apple/EeperTV/Local/eeper-ca.pem apple/EeperPhone/Local/
   ```

   If eeper's CA ever changes, `eeper-up.sh` says so. Fetch it again and reinstall the app.

If you built the Apple TV app when this folder was named `tvos/`, move your two files
instead. Git ignores them, so it did not move them:

```bash
mv tvos/Config/Local.xcconfig apple/Config/
mkdir -p apple/EeperTV/Local && mv tvos/EeperTV/Local/eeper-ca.pem apple/EeperTV/Local/
```

Without the CA file the app still builds, but it cannot reach eeper.

## Install on the Apple TV

1. On the Apple TV, open Settings, Remotes and Devices, Remote App and Devices. Keep it open.
2. On the Mac, open `apple/Eeper.xcodeproj` in Xcode. Open Window, Devices and Simulators,
   select the Apple TV, and pair it with the code it shows.
3. Select the Apple TV as the run destination, and press Run.

Apps installed this way stop opening after a year (they expire with the development
profile). Run them again from Xcode to renew. TestFlight is the other option, but its builds
expire after 90 days.

## Sign in on the TV

1. In eeper on your phone or computer, open Settings, TV access, and press **Create sign-in
   token**. Copy the token.
2. On the TV, open eeper. Check the address, select the Token field, and paste the token
   with your iPhone's keyboard (the iPhone shows a prompt when the TV asks for text).
3. Press **Sign in**.

The token can watch and listen, but cannot change any settings. To sign a TV out, revoke its
token in the same Settings card.

## Using it

- The camera plays full screen. The label at the top left says **LIVE** only while the
  picture is really showing. Otherwise it says **Connecting…**, **Reconnecting…** or
  **No picture**, and the app reloads a stalled stream by itself. If you pause the player,
  it says **Paused**; the app goes back to live when you open it again.
- The screensaver does not start while the app shows the camera screen.
- Picture-in-picture: show the player controls with the remote, then choose the
  picture-in-picture button. The camera keeps playing in a corner while you use other apps.
  Opening eeper again ends picture-in-picture and shows the camera full screen.
- The player's menu bar has **Camera** (when there is more than one) and **Sign out**.
- When eeper has paused the camera because the crib reads empty, the TV says so and offers
  **Start anyway**, for 30 minutes, the same as the web app.

## iPhone and iPad

The iPhone app is a viewer: the live camera with the room sound. It needs iOS 17 or later,
and **Tailscale** on the phone, signed in to the same tailnet as eeper. The web app stays the
place for settings, history and everything else.

### Install on the iPhone

1. Do the one-time setup above, with `EEPER_IOS_BUNDLE_ID` and the CA file in
   `apple/EeperPhone/Local/`.
2. Connect the iPhone to the Mac, or pair it over the network in Xcode under Window,
   Devices and Simulators. The iPhone asks you to turn on Developer Mode the first time.
3. Open `apple/Eeper.xcodeproj`, select the **EeperPhone** scheme and your iPhone, and
   press Run.

The app has no icon yet. It expires and renews in the same way as the Apple TV app.

### Sign in on the iPhone

1. In eeper in your browser, open Settings, TV access, and press **Create sign-in token**.
   Name it after the phone, and copy the token.
2. In the app, check the address, paste the token, and press **Sign in**.

Each device should have its own token, so that you can revoke one without the others.

### What works

- The live camera, with the room sound. The label says **LIVE** only while the picture is
  really showing. Otherwise it says **Connecting…**, **Reconnecting…** or **No picture**,
  and the app reloads a stalled stream by itself.
- The sound keeps playing with the screen locked or another app in front. The lock screen
  shows **eeper – _camera name_** with Play and Pause.
- Picture-in-picture: go to the Home Screen while the camera plays, or use the button in
  the player.
- A camera menu, when eeper has more than one camera.
- **No baby detected in crib** with **Start anyway**, for 30 minutes, the same as the web
  app.
- **Try again** when the app cannot reach eeper. The app also checks its connection every
  time you open it again.
- The gear button shows the eeper address, the app version and **Sign out**.

### Known limits

- The picture and the sound are a few seconds behind live. That is the cost of HLS, which
  gives picture-in-picture and sound with the screen locked. For the lowest delay, use the
  web app.
- The sound stops when the crib reads empty and eeper turns the camera off. iOS then puts
  the app to sleep, so the sound does not come back by itself. Open the app again. The same
  happens when the stream is lost for more than a short time while the phone is locked.
- A call, or another app's sound, pauses eeper's sound. It comes back when iOS says the
  other sound has ended. If it does not, press Play on the lock screen or open the app.
- No notifications yet. Until the app has them, add the web app to the Home Screen and turn
  on Notifications on its Tonight view.
- AirPlay is off, because another device cannot play this phone's stream address.

## How it works

The app never talks to go2rtc directly. It calls eeper's API with the token, over HTTPS
pinned to eeper's CA. For video, eeper relays go2rtc's HLS stream at
`/api/v1/cameras/{id}/hls/stream.m3u8` (fMP4 video, with the room microphone transcoded to
AAC while a TV is watching).

AVPlayer cannot send the token or trust eeper's CA by itself. So the app runs a small relay on
the device's own loopback interface: AVPlayer reads plain HTTP from `127.0.0.1`, and the relay
fetches each request from eeper over HTTPS with the token. The relay accepts only camera HLS
paths, under a random prefix that changes every launch.

The app has one App Transport Security exception, for `*.ts.net`. A Raspberry Pi 4 has no AES
instructions, so eeper's TLS 1.3 connections use ChaCha20-Poly1305. ATS's forward-secrecy
check refuses that cipher, and the connection fails with "A TLS error caused the secure
connection to fail". The exception turns that check off and requires TLS 1.3 instead. Every
TLS 1.3 cipher has forward secrecy, and the app still accepts only eeper's own CA.

## Development

The code both apps share is the `EeperKit` Swift package. Its `EeperKit` library has no UI:
the API client, the relay and the sign-in state. Its `EeperUI` library has the eeper colors
and a few SwiftUI views, which the iPhone app uses. The package also builds for macOS, so
its tests run without a simulator:

```bash
cd apple/EeperKit && swift test
```

Build the apps without signing, to check that they compile:

```bash
xcodebuild -project apple/Eeper.xcodeproj -scheme EeperTV -destination 'generic/platform=tvOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project apple/Eeper.xcodeproj -scheme EeperPhone -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
