# Kum (קום) - a talking alarm clock for iPhone

A Hebrew, right-to-left iPhone alarm that talks to you, by name, until you prove you are awake,
then checks again a few minutes later that you did not go back to bed.

## How it works
- **Evening:** set the wake time, what is waiting tomorrow (typed or dictated), an optional
  leave-home time and how hard it should push (gentle / nudnik / merciless).
- **Alarm chain:** AlarmKit alarms at the wake time and every N minutes for M minutes. They ring
  through Silent mode and Focus, even if the app was closed. Only passing the conversation cancels the rest.
- **Conversation:** OpenAI Realtime API over a WebSocket (`gpt-realtime-2.1-mini` by default),
  PCM16 24 kHz both ways, server VAD with barge-in. The model calls `confirm_awake` when convinced;
  the app adds its own floor (at least 3 clear answers and 60 seconds) before it releases you.
  When you go quiet the app nudges the model to push harder.
- **Night mode:** the app keeps itself alive overnight with silent audio (mixable), so in the morning
  it can start talking without a tap. The alarm chain is the safety net when iOS stops it anyway.
- **Surprise check:** 12-18 minutes after you pass, another alarm chain and a short check conversation.
- **Offline fallback:** no key or no connection - the phone's Hebrew voice keeps nagging and three
  sums on screen prove you are awake.
- **Loud:** media volume is raised during a real wake-up (hidden system volume view).
- **Signing expiry:** a sideloaded build with a free Apple ID expires after 7 days. The app reads the
  expiry from its embedded profile, warns on the home screen, when arming past it, and by a notification.

## Evidence behind the wake-up
- Default alarm and call ringtone: a low, harmonically rich 520 Hz square-wave tone in the temporal-3
  pattern, which woke more deep sleepers than high-pitched tones in the smoke-alarm research.
- A human voice that uses his name; objective checks (reaction time, voice measurements) instead of
  asking him; the surprise check 12-18 minutes later (sleep inertia usually lasts 15-30 minutes).
- After waking: full screen brightness, a nudge to drink coffee or water and turn the lights on, and
  upbeat melodic music (Kum/Sounds/kum_morning.wav, generated with ElevenLabs Music).

## Secrets
The OpenAI API key is entered on the phone (paste, or scan a QR code shown on the computer) and kept
in the iOS keychain. It is never in this repository or in the build.

## Build
No Mac needed. Every push runs `.github/workflows/build.yml` on a GitHub-hosted Xcode 27 runner:
XcodeGen generates the project from `project.yml`, `xcodebuild archive` builds it unsigned, and the
`Kum.ipa` artifact is signed and installed with iloader (free Apple ID: 7-day signing).
`.github/workflows/tests.yml` runs the unit tests (`KumTests`) on a simulator.

The app icon is generated with `python tools/make_icon.py`.

## Layout
- `Kum/App` - app entry, state (`AppModel`)
- `Kum/Engine` - alarms (AlarmKit), realtime client, audio, the wake session, prompts and pure logic
- `Kum/Screens` - onboarding, home, evening setup, wake screen, settings
- `Kum/Design` - tokens, components, the orb
- `KumTests` - unit tests for the pure logic
