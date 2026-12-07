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

## Step 2: what this can plug into

`verify` answers through its exit code, so wrappers stay simple. Options:

| Approach | Unlocks after sleep/lock? | Notes |
|---|---|---|
| Authorization plugin | Probably not | As far as I know, macOS 11+ doesn't run plugins at the lock screen. With FileVault on, your boot password logs you straight in, so the login window rarely appears. |
| Lock-screen helper | Yes | A background agent runs `verify` when the screen locks and types your password, stored in the Keychain. Works, but it's a hack and needs Accessibility permission. |
| Apple Watch unlock | Yes | Built into macOS and the most secure option. |
