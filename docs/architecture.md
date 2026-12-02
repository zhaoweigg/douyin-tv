# Anonymous feed prototype

Confirmed scope: recommendations selected by Douyin for an anonymous visitor.
No curated playlist, login flow, imported browser profile, or account features.

```text
Apple TV (SwiftUI + AVPlayer)
    |   GET /api/feed · pairing header                    --> list of videos
    |   GET /api/media/<video id> · pairing query, ranges --> fallback only
    |
    |                                   +--> Douyin video CDN (HTTPS, direct)
    v                                   |    the normal path for video bytes
Douyin TV Companion (macOS app, same network)
    A WebKit view showing Douyin's public guest page, in the app's own storage
    Observes the recommendation JSON that page loads
    Gives the TV each video's CDN address, and can relay it as a fallback
        |
Douyin guest website
```

Each feed entry carries two addresses: `directURL`, Douyin's own HTTPS video
address, and `playbackURL`, the relay through the companion. The TV plays
`directURL` and, if that item fails, continues from the same position on
`playbackURL`. A feed without `directURL` (the earlier Python bridge) plays
through the relay as before.

## Why a Mac, and why a real browser view

tvOS has no web view, and a native AVPlayer cannot render a Douyin webpage.
Douyin's documented account video APIs concern authorized account access and
do not establish an anonymous recommendation API.

Observed on 2026-11-30 from one residential network:

- A plain HTTP request for the guest page receives a JavaScript challenge
  page, and the feed endpoint returns an empty body to a request without the
  page's own parameters. The TV cannot fetch the feed directly.
- A headless Chromium driven by automation (the earlier Python bridge)
  receives a slider verification page. The same bridge with a visible browser
  window played a live recommendation in the simulator on 2026-11-29.
- A WebKit view inside a Mac app receives the guest page and its
  recommendations.
- The video CDN answers a request that carries no cookies and no special
  headers, including from AVPlayer. It refuses a request whose Referer names
  another site. No cookies apply to the CDN host.
- Each video address carries an expiry time about 3 to 4 hours after the feed
  was fetched.

The companion therefore loads the real page in a WebKit view and observes the
data that page loads. No private API signatures or authentication mechanisms
are reimplemented, and verification checks are never automated: when Douyin
shows one, the app opens its window and the person at the Mac completes it.

An iPhone or iPad could host the same web view, but iOS suspends it when the
app leaves the foreground. A Mac app keeps running with no window on screen.

## A creator's page

Douyin's desktop creator page loads for a guest, but its request for the
creator's videos came back empty in testing, so it shows nothing. Douyin's
public share pages, the ones a shared link opens for someone without the app,
do serve a guest:

- `https://www.iesdouyin.com/share/user/<creator id>` requests a list of the
  creator's recent videos (15 in testing): identifiers, captions, cover
  images and lengths, but no video addresses.
- `https://www.iesdouyin.com/share/video/<video id>` plays one video. Its
  player is given an address on `www.iesdouyin.com` that redirects to the
  video CDN. AVPlayer follows it with no cookies or special headers. This is
  the 720p copy carrying Douyin's watermark, which is what the share page
  itself plays.

`CreatorPages` loads these in a second WebKit view, so browsing a creator
never disturbs the feed page. They are Douyin's mobile pages, so that view
presents itself as mobile Safari. As with the feed, the pages run untouched:
the app copies the list the page requests and reads the address the page's
own player was given. It builds no addresses of its own beyond the two page
links above, whose identifiers are checked to be plain text first.

The creator identifier (`sec_uid`) comes from the feed data and reaches the TV
as `authorID`. Two more routes serve the TV, both behind the pairing code:

- `GET /api/creator/<creator id>` returns `{"videos": [{id, title, coverURL,
  duration}]}`. A list is kept for ten minutes.
- `GET /api/video/<video id>` returns `{"video": {...}}` in the same shape as
  a feed entry, with `directURL` set to the share page's address and
  `playbackURL` to the relay.

The TV loads cover images straight from Douyin's image CDN, which answered
without cookies or a Referer.

The share pages repeatedly try to open the Douyin app through a custom link
(`snssdk1128://`). Left alone, macOS shows a "no application set to open the
URL" dialog for every attempt, so both web views refuse any navigation that is
not a web address.

## Following, and what an account would be needed for

Following on Douyin belongs to an account, and this app uses none. **Follow**
in the TV app therefore keeps a list on the Apple TV (`FollowList`, stored in
the app's preferences, at most 200 creators). Nothing about it is sent to the
Mac or to Douyin, it does not sync to other devices, and it does not change
the recommendations.

Search is not offered. On 2026-11-30 Douyin answered a guest's search page
(`www.douyin.com/search/<keyword>`) with its verification page, for both
desktop and mobile layouts, and its mobile search site reported no results.
Whether results appear after a person completes the check was not tried.

## Running in the background

The companion is an agent app (`LSUIElement`): a menu-bar icon, no Dock icon.
The web view lives in a window that is created at launch but stays closed.
`PageWindow` opens it when the session reports a verification check and closes
it again when the visit is let through; **Show Douyin Page** opens it by hand.
**Start at Login** registers the app as a login item through `SMAppService`.
The app opts out of App Nap so the TV's requests are answered promptly; the
Mac may still sleep when idle.

WebKit treats the page as hidden when its window is closed, covered, or the
screen is locked, and runs it slowly. Observed on 2026-11-30:

- Hidden, the first recommendations arrived about 75 to 80 seconds after
  launch. In a visible window earlier the same day they arrived in about
  2 seconds.
- Reloading a hidden page before it finishes only restarts the slow load, so
  the session gives each visit up to 150 seconds before starting another.
- Later visits in the same run delivered in about 6 to 16 seconds, once in
  67 seconds. Each visit brings about 8 to 10 videos, some already seen.
- Moving down the feed with the down-arrow key brought nothing new while the
  page was hidden, so nearly all further videos came from fresh visits.

## Companion

`Companion/Core` is a Swift package target with no interface code:

- `GuestFeedParser` extracts videos from feed JSON and from JSON embedded in
  the page. It skips ads and entries without a playable H.264 address.
- `HTTPListener` is a small HTTP/1.1 server on Network.framework.
- `BridgeServer` implements the protocol above: pairing, one feed request at a
  time, and the fallback streaming relay, which forwards `Range` and media
  headers without writing videos to disk.

`Companion/App` is the macOS app:

- `WebGuestSession` owns the web view. A script added before the page's own
  scripts copies responses from the page's `/aweme/` requests to the app and
  keeps the page's player muted. It sends no requests of its own.
- When the TV is close to running out of videos, the session waits for a
  visit that is still loading, then moves down the feed and, if the page
  offers nothing new, starts a fresh visit to the guest page. Videos already
  found stay playable.
- `CompanionModel` starts the server, keeps the pairing code and port across
  launches, and manages the login item.
- `CreatorPages` owns the second web view for creators' public pages.
- `PageWindow` holds both web views and the status header. The creator view
  sits behind the feed page and comes forward only for a verification check.

## Session and transport

Guest cookies stay on the Mac. The TV receives each video's CDN address,
accepts it only if it is plain HTTPS without credentials, and otherwise uses
the relay. The relay address must be on the companion's own origin.
Recommendations are deduplicated and recent video metadata is bounded to 240
entries.

Because the addresses expire, neither app hands out old ones. The companion
drops a video that has waited more than an hour for the TV to ask, and the TV
drops videos it has held unplayed for more than 90 minutes and asks for new
ones. Before this rule, a TV that came back the next day was given the videos
queued the day before, and every one failed to play.

The pairing code is created on first launch, stored in the app's preferences,
and omitted from logs. It grants access to the companion only. HTTP is limited
to Bonjour names and localhost on the TV side; a remote connection should
terminate HTTPS at a trusted reverse proxy.

The companion keeps Douyin's guest cookies in the app's own website data so a
verification check does not have to be repeated on every launch. **Reset guest
session** clears it. Nothing is read from Safari or another browser.

Diagnostic logs (subsystem `dev.douyintv.companion`) record page titles and
counts only, never addresses, cookies, or the pairing code. The TV app logs
(subsystem `dev.douyintv.app`) which path each video took, without addresses.

## Limits and next verification

- A physical Apple TV has not been tested. That check must cover Local Network
  permission on the TV, the macOS firewall prompt for incoming connections,
  and Chinese text at viewing distance.
- Skipping within a video, moving between videos, and automatic advance were
  not exercised in the simulator, which offers no way to press the remote from
  a script. Loading the feed, playing the first video directly, the fallback
  to the relay, the progress bar, and the full-screen layout were.
- Direct playback was only tried from the network that fetched the feed.
  Whether the CDN ties an address to that network, and what it answers after
  the address expires, are untested. An expired address also fails through
  the relay, so the viewer has to move to the next video.
- The hidden page was exercised for a few minutes at a time. Whether it keeps
  delivering after hours in the background is untested, as is how often fresh
  visits stop bringing videos the viewer has not seen.
- **Start at Login** has not been exercised; registering changes the Mac's
  login items. The automatic opening of the window for a verification check
  has not been seen in practice, because Douyin showed no check during
  testing.
- The Mac must be on and awake whenever the TV needs more videos (it asks for
  a few at a time). Nothing wakes a sleeping Mac for the TV.
- A creator's page shows only the recent videos Douyin's share page lists, not
  their full history, and does not load further pages. About half of the
  ten creators tried showed a guest no list; whether that depends on the
  creator or on how many pages were opened in a short time is unknown. Moving between a creator's videos with the remote,
  and the automatic window for a verification check on these pages, have not
  been exercised.
- Pressing Follow, unfollowing by press-and-hold, and opening a creator from
  Following were not exercised with a remote; the list logic is covered by
  tests and the screens were checked with a stored list.
- The feed JSON shape and CDN requirements can change. The presence of a
  public guest website does not guarantee uninterrupted guest access from
  every network.

Both apps carry the project's own icon, a TV screen holding an upright video;
it is not Douyin's logo. `swift scripts/make_icons.swift` redraws every size,
the tvOS layers and the Top Shelf images.

Production distribution additionally needs accessibility review,
privacy and platform review, and a decision about maintaining the companion.
This repository starts the prototype; it is not a released product.

## Sources inspected

- [Apple tvOS development](https://developer.apple.com/tvos/)
- [Apple AVPlayer](https://developer.apple.com/documentation/avfoundation/avplayer)
- [Apple remote move commands](https://developer.apple.com/documentation/swiftui/view/onmovecommand(perform:))
- [Apple WKWebView](https://developer.apple.com/documentation/webkit/wkwebview)
- [Apple Network framework](https://developer.apple.com/documentation/network)
- [Douyin public guest recommendations](https://www.douyin.com/?recommend=1)
- [Douyin account-video API documentation](https://open.douyin.com/platform/resource/docs/openapi/video-management/douyin/search-video/account-video-list/)
