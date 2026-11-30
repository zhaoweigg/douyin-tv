# Douyin TV

A native Apple TV prototype for **Douyin's anonymous recommended feed**, with
no Douyin account or login. SwiftUI handles the TV interface and AVPlayer
handles playback. A companion Python bridge runs on a computer on your network.

This is an independent prototype, not an official Douyin app.

## Current status

- Native tvOS app with previous/next, play/pause, full screen, automatic next
  video, background pause, connection settings, and playback error recovery.
- Isolated guest bridge reads recommendations loaded by Douyin's public website
  and relays video bytes, including AVPlayer's range requests.
- Pairing protects the local bridge. The pairing code is **not a Douyin login**.
- An explicitly labeled Apple HLS sample lets you check playback separately.

Anonymous recommendation playback was observed on Douyin's website during
initial research. **The bridge-to-Apple-TV integration is experimental and has
not yet been verified with a live Douyin feed end to end.** Guest access can
vary by network, region, and changes to Douyin's website.

## Run the bridge

Python 3.9+ and a computer that can access douyin.com are required.

```sh
cd ~/workspace/douyin-tv
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r bridge/requirements.txt
python -m playwright install chromium
python -m bridge.server --host 0.0.0.0
```

Keep the terminal running. Enter its `.local` address and eight-character pairing
code in the TV app's **Settings**. The Apple TV and computer must be on the same
network. Allow incoming local connections if macOS asks.

Use `--public-url http://YourMac.local:8787` if the displayed hostname is not your
computer's Bonjour name. The app accepts HTTP for `.local` names and `localhost`;
use HTTPS for a remote bridge. A numeric HTTP address is deliberately not
accepted so the app does not need a global App Transport Security exception.

The default without `--host 0.0.0.0` listens only on the computer itself.
This is a local development bridge; do not expose it directly to the internet.

### If guest videos do not load

```sh
python -m bridge.server --host 0.0.0.0 --headed
```

This opens the bridge's separate, temporary browser so you can inspect what
Douyin is serving. It never reads your normal browser profile, imports cookies,
or signs in. Ordinary anonymous session cookies remain in memory and disappear
when the process exits. If Douyin requires login, verification, or denies guest
access, the prototype reports the failure. It does not bypass access controls.

## Run the TV app

1. Open `DouyinTV.xcodeproj` in Xcode.
2. Select the **DouyinTV** scheme and an Apple TV simulator, then Run.
3. For a physical Apple TV, choose your signing team and paired device.
4. Choose **Connect bridge** and enter the bridge address and pairing code.

The app targets tvOS 18 or later. The repository includes the generated Xcode
project. To regenerate it after changing targets or build settings, install
[XcodeGen](https://github.com/yonaskolb/XcodeGen) and run `xcodegen generate`.

Remote controls:

- Select the on-screen previous/play/next buttons during normal viewing.
- Use the Siri Remote Play/Pause button at any time.
- In full screen, Up selects the previous video; Down selects the next.
- Select toggles playback in full screen; Menu/Back returns to the controls.

## Development checks

```sh
swift test --scratch-path /tmp/douyin-tv-swift-tests
python3 -B -m unittest discover -s bridge/tests -v
xcodebuild -project DouyinTV.xcodeproj -scheme DouyinTV \
  -sdk appletvsimulator -destination 'generic/platform=tvOS Simulator' \
  -derivedDataPath /tmp/douyin-tv-build CODE_SIGNING_ALLOWED=NO build
```

Swift tests validate bridge configuration and the feed contract. Python tests
cover recommendation parsing, deduplication, pairing, failure responses, and an
actual HTTP video relay with byte ranges. They use local fixtures, not Douyin.

Initial verification: the tvOS simulator SDK build passes, as do six Swift tests
and ten Python tests. This computer does not currently have a tvOS simulator
runtime installed, so the TV interface has not yet been launched or visually
verified here.

See [architecture](docs/architecture.md) for the integration boundary and limits.
