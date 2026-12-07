# faceunlock: step 1, face recognition

A command-line tool that enrolls your face with the Mac's built-in camera and
then checks whether the person in front of it is you. It does **not** unlock
anything yet. Step 2 wires it into unlocking.

It uses Apple's Vision framework for face detection, landmarks and a basic
blink check. Nothing leaves your Mac.

## Build

Needs Xcode or the Command Line Tools (`xcode-select --install`), macOS 13+.

```bash
cd face-unlock
swift build -c release
```

The binary is at `.build/release/faceunlock`. Optionally copy it to your PATH:

```bash
sudo cp .build/release/faceunlock /usr/local/bin/
```

The first run asks for camera access for your terminal app. If you clicked
Don't Allow, turn it on in System Settings > Privacy & Security > Camera.

## Use

```bash
faceunlock enroll          # ~15 s: look at the camera, slowly move your head a little
faceunlock watch           # live scores: use this to check and tune
faceunlock verify -v       # blink once; exit code 0 = you, 1 = not you, 2 = error
faceunlock info
faceunlock reset
```

## Tune it with `watch`

Lower score = more similar. Enrolling saves a starting threshold, but test it:

1. Run `faceunlock watch` and note your scores in normal light, in dim light,
   and with and without glasses.
2. Point the camera at a photo of you on your phone, and at another person if
   someone is around. Note those scores.
3. Pick a threshold between the two groups and pass it with
   `--threshold`, or re-enroll with `faceunlock enroll --threshold X`.

If your scores and the other person's overlap, the default model can't tell you
apart reliably. Use a real face-recognition model (below).

## Accuracy: use a proper model for real use

By default the tool uses Vision's generic image feature print. It works out of
the box, but it was trained to describe whole images, not to tell people apart.
For real use, pass a Core ML face-recognition model, such as MobileFaceNet or
ArcFace converted with `coremltools`. It must take an image as input and output
one vector:

```bash
faceunlock enroll --model ~/Models/FaceEmbedding.mlpackage
```

The model path is saved with your enrollment, so `verify` and `watch` use it
automatically.

## Security limits

- A normal webcam has no depth sensor. The blink check stops a printed photo,
  but **a video of you on a phone screen can pass**.
- The template (`~/Library/Application Support/FaceUnlock/template.json`,
  permissions 0600) holds face vectors, not photos. It is still biometric data:
  don't share it.
- Treat this as a convenience, never as stronger than your password.

## Step 2: unlock the lock screen

A background agent watches for the screen to lock. When the display wakes on a
locked screen (you open the lid, or press a key after the display slept), it
looks for your face for up to 20 seconds. If you match and blink, it types your
Mac password, saved in your login keychain, into the lock screen.

### Install

```bash
./install.sh
```

It builds the app, installs `~/Applications/FaceUnlock.app`, asks for your Mac
password (checked before saving) and starts the agent. Run it again after every
code change; it asks for the password again because the app's signature changes.

### Test the typing first

macOS may block typed keys at the lock screen. Check that on its own:

```bash
~/Applications/FaceUnlock.app/Contents/MacOS/faceunlock unlock-test
```

Lock the screen when it says to. About 8 seconds later the Mac should unlock by
itself. Back in Terminal it prints SUCCESS or FAILED. Terminal needs
Accessibility permission for this test.

### See what the agent is doing

```bash
tail -f ~/Library/Logs/faceunlock.log
```

### Safety rules built in

- It ignores wakes in the first 10 seconds after you lock, so locking on purpose
  doesn't immediately unlock again.
- It types only if the system reports the screen as locked at that moment.
- If the Mac is still locked after typing, it stops trying until you unlock by
  hand. Repeated wrong passwords could lock your account.
- The Keychain is read without prompts. Nothing pops up at the lock screen.

### Limits

- After a restart you still type your password (FileVault).
- If the display stays on after you lock, there's no wake event, so nothing
  happens until the display sleeps and wakes.
- A video of you on a phone can pass the blink check.

### Uninstall

```bash
./uninstall.sh          # keeps your enrolled face
./uninstall.sh --all    # also deletes it
```
