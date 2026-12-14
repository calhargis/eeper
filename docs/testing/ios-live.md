# iPhone app [MANUAL] — live view on a real iPhone

**Criterion:** The iPhone app (`apple/EeperPhone`) shows the live camera, keeps the room
sound with the screen locked, and recovers by itself. A simulator cannot show these: it has
no lock screen sound, no real picture-in-picture and no Tailscale.

**Record the result** in [PROGRESS.md](../PROGRESS.md), with the date, the iPhone model and
the iOS version.

## Prerequisites

- eeper is running, with one camera that has sound, and the thermal sensor for the
  empty-crib steps.
- The app is installed on the iPhone as [apple/README.md](../../apple/README.md) says, and
  Tailscale is connected on the iPhone.
- A sign-in token for this iPhone, from Settings, TV access in the web app.

## Steps

1. **Sign in.** Open the app. Check that the address is filled in. Paste the token with the
   paste button and press **Sign in**.
   **Pass:** the live screen opens. A wrong token gives a message that names Settings, TV
   access.
2. **Picture.** Wait for the picture.
   **Pass:** the label says **LIVE** with the camera name, and only after the picture
   shows. The picture moves and the room sound plays.
3. **Rotate and full screen.** Turn the iPhone to landscape, then use the player's
   full-screen button and leave full screen again.
   **Pass:** the picture keeps playing in every step.
4. **Locked screen, 10 minutes.** Lock the iPhone and listen for 10 minutes.
   **Pass:** the sound does not stop. The lock screen shows **eeper – _camera name_**. Pause
   stops the sound, and Play starts it again. After unlocking, the picture moves within a
   few seconds. Write down what the label says before it does.
5. **Another sound, screen locked.** Lock the iPhone with eeper's sound playing. Then do
   each of these: let a 1-minute timer ring and stop it; call the iPhone from another phone,
   answer, and end the call; open another app and play a video with sound for 30 seconds,
   then pause it and lock the iPhone again.
   **Pass:** eeper's sound stops while the other sound plays, and does not cut into it.
   After the timer and after the call, eeper's sound comes back by itself within 30
   seconds. After the video, the sound comes back by itself, or with Play on the lock
   screen. Write down which.
6. **Picture-in-picture.** Unlock, and go to the Home Screen while the camera plays.
   **Pass:** the picture moves to a small window, with sound. The button in the small window
   brings the picture back into the app, and the label says **LIVE** again.
7. **Open eeper during picture-in-picture.** Start picture-in-picture again. Open eeper from
   the Home Screen while the small window plays.
   **Pass:** the picture returns into the app, or the small window stays and the label says
   **Picture in Picture**. The label never says **LIVE** while the picture is in the small
   window. If the small window stays, close it with its X, and write down what the label
   and the sound do.
8. **Lock in picture-in-picture.** Start picture-in-picture again, and lock the iPhone.
   **Pass:** the sound keeps playing. If iOS pauses it, write that down; Play on the lock
   screen must start it again. After unlocking, the picture is live within 30 seconds.
9. **A lost stream.** Turn Tailscale off on the iPhone for 20 seconds, then on again.
   **Pass:** the label says **Reconnecting…** or **Can't reach eeper**, never **LIVE** over a
   still picture. The picture comes back by itself within 1 minute.
10. **One hour in the background.** Pause the player, go to the Home Screen and leave the
    iPhone for 1 hour. Open the app again.
    **Pass:** the live picture comes back by itself within 30 seconds, without **Sign in**.
11. **Empty crib.** With presence gating on, leave the crib empty until eeper turns the
    camera off.
    **Pass:** the app says **No baby detected in crib**. **Start anyway** brings the picture
    back within 30 seconds.
12. **Empty crib, screen locked.** Press **Start anyway** and lock the iPhone with the sound
    playing. Leave the crib empty until eeper turns the camera off again (30 minutes). Then
    press **Start anyway** in the web app on another device, and wait 2 minutes.
    **Pass:** before locking, the note under the player says that the sound stops when
    eeper turns the camera off. The sound stops with the camera and stays off, which is a
    known limit. Write down what the lock screen shows after the sound stops. Opening the
    app brings the picture and the sound back within 30 seconds.
13. **Sign out.** Press the gear button, then **Sign out**.
    **Pass:** the sign-in screen shows, and the sound has stopped. Sign in again, start
    picture-in-picture with the player's button, and sign out once more. Write down if the
    small window stays.

Every screen must show the line "Not a medical device — a sleep-insight and awareness tool
only."
