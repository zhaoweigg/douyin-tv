# Douyin TV

A native Apple TV prototype for **Douyin's anonymous recommended feed**, with
no Douyin account or login. SwiftUI handles the TV interface and AVPlayer
handles playback. A companion app on a Mac on your network opens Douyin's
public guest page and gives the TV the list of videos; the TV then streams
each video from Douyin's video servers itself.

This is an independent prototype, not an official Douyin app.

## Current status

- Native tvOS app with previous/next, play/pause, full screen, a progress bar,
  skipping back and forward in full screen (left and right on the remote),
  automatic next video, background pause, connection settings, and playback
  error recovery.
- **Douyin TV Companion**, a native macOS app that runs in the background: an
  icon in the menu bar, no Dock icon, and no window in normal use. It loads
  Douyin's guest page, reads the recommendations that page loads, and hands
  the TV each video's address. No terminal, Python, or separate browser
  install is needed.
- The TV plays each video straight from Douyin's video server. If that address
  cannot play, it continues from the same position through a relay in the
  companion.
- **A creator's page.** From any recommended video, **More from this creator**
  opens a grid of that creator's recent videos, as Douyin's public share page
  shows them to a guest. Choosing one plays it, and previous and next then move
  through that creator's videos until you choose **Back to For you**.
- **Follow and Following.** **Follow** under a video or on a creator's page
  adds the creator to **Following**, a list that opens their page again later.
  The list is kept on the Apple TV only. It is not a Douyin follow: the app
  uses no account, so Douyin is never told.
- Pairing protects the connection between the TV and the Mac. The pairing code
  is **not a Douyin login**.
- An explicitly labeled Apple HLS sample lets you check playback separately.

Checked on 2026-11-30 on one Mac and network: the companion loaded the guest
feed, and the TV app in the tvOS 27.2 simulator played guest recommendations
directly from Douyin's video server, and fell back to the relay when given a
direct address that could not play. With its window closed, the companion
needed about 80 seconds after launch before the first videos, then supplied
more in roughly 6 to 16 seconds per batch (once 67 seconds). A creator's list arrived in about 2 seconds and one of their videos opened in
about 1; about half of the creators tried showed a guest no list at all. On a physical
Apple TV only feed playback has been seen working; **Start at Login** has not
been exercised. Guest access can vary by network, region, and changes to Douyin's
website.

## Run the companion on your Mac

1. Open `DouyinTV.xcodeproj` in Xcode.
2. Select the **DouyinTVCompanion** scheme and **My Mac**, then Run.
3. The first launch opens a window once, showing the address and the pairing
   code to enter on the Apple TV. After that the app stays in the menu bar;
   click its icon to see the address, the code, and its status.

To keep it running as a background service, copy the built app to the
Applications folder, open it from there, and choose **Start at Login** in its
menu. Xcode's **Product > Show Build Folder in Finder** shows where the built
app is. The Mac has to be awake when the TV asks for more videos, which it
does every few videos.

The app is signed to run on your own Mac and needs no developer team. Allow
incoming connections if macOS asks; the Apple TV cannot reach the Mac otherwise.

- The address and pairing code stay the same between launches, so the TV stays
  connected. Choose **Show Douyin Page**, then **New pairing code** in the
  window's menu, to replace the code.
- The app listens on port 8787. If another app already uses it, the next free
  port is chosen and kept; the menu always shows the address in use.
- If Douyin asks for a verification check, the app opens its window with the
  Douyin page and the menu-bar icon changes to a warning. Complete the check
  yourself; the app never attempts it. The window closes again once Douyin
  lets the visit through.
- Give the app a minute or two after it starts. With no window on screen, macOS
  runs the page slowly and the first videos take about 80 seconds.
- The app keeps Douyin's guest site data in its own storage, separate from
  Safari and every other browser. **Reset guest session** clears it. Signing in
  to Douyin is not needed and not supported.

## Run the TV app

1. Select the **DouyinTV** scheme and an Apple TV simulator, then Run.
2. For a physical Apple TV, choose your signing team and paired device.
3. Choose **Connect to Mac** and enter the address and pairing code from the
   companion's menu-bar menu.

The Apple TV and the Mac must be on the same network. The TV app accepts HTTP
for `.local` names and `localhost` and requires HTTPS otherwise. A numeric HTTP
address is deliberately not accepted so the app does not need a global App
Transport Security exception.

The TV app targets tvOS 18 or later; the companion targets macOS 14 or later.
The repository includes the generated Xcode project. To regenerate it after
changing targets or build settings, install
[XcodeGen](https://github.com/yonaskolb/XcodeGen) and run `xcodegen generate`.

Remote controls:

- Select the on-screen previous/play/next buttons during normal viewing.
- Use the Siri Remote Play/Pause button at any time.
- In full screen, Up selects the previous video; Down selects the next.
- Select toggles playback in full screen; Menu/Back returns to the controls.
- Choose **Comments** during normal viewing or hold Select in full screen.
  Select a comment to read its full text or open its replies. Use **More**
  to load another page and Menu/Back to return to playback.
- The Mac companion loads the comments and replies that Douyin shows to guests.

## Development checks

```sh
swift test --scratch-path /tmp/douyin-tv-swift-tests
xcodebuild -project DouyinTV.xcodeproj -scheme DouyinTVCompanion \
  -destination 'platform=macOS' -derivedDataPath /tmp/douyin-tv-build build
xcodebuild -project DouyinTV.xcodeproj -scheme DouyinTV \
  -sdk appletvsimulator -destination 'generic/platform=tvOS Simulator' \
  -derivedDataPath /tmp/douyin-tv-build CODE_SIGNING_ALLOWED=NO build
python3 -B -m unittest discover -s bridge/tests -v
```

Swift tests cover the TV's connection settings and feed contract, and the
companion's recommendation parsing, cookie selection, pairing, failure
responses, the direct address in the feed, and an actual HTTP video relay
with byte ranges. They use local
fixtures, not Douyin.

## The earlier Python bridge

`bridge/` holds the first bridge: a terminal program that drives Chromium
through Playwright. It speaks the same protocol as the companion, so the TV
app works with either. On 2026-11-29 the tvOS 27.2 simulator played a live
recommendation through it using its visible browser (`--headed`). Its headless
browser received a verification page and returned no videos. The companion app
is the supported path. Setup, if you want to compare:

```sh
python3 -m venv .venv && source .venv/bin/activate
python -m pip install -r bridge/requirements.txt
python -m playwright install chromium
python -m bridge.server --host 0.0.0.0 --headed
```

See [architecture](docs/architecture.md) for the integration boundary and limits.
