# Anonymous feed prototype

Confirmed scope: recommendations selected by Douyin for an anonymous visitor.
No curated playlist, login flow, imported browser profile, or account features.

```text
Apple TV (SwiftUI + AVPlayer)
    GET /api/feed · pairing header
    GET /api/media/<video id> · pairing query, HTTP byte ranges
        |
Local Python bridge
    Separate ephemeral Chromium context
    Observe recommendation JSON from normal Douyin website requests
    Relay the site's media URLs with matching guest cookies and Referer
        |
Douyin guest website and video CDN
```

A native AVPlayer cannot render a Douyin webpage. Douyin's documented account
video APIs concern authorized account access and do not establish an anonymous
recommendation API. The bridge instead observes the data loaded by the public
guest webpage. No private API signatures or authentication mechanisms are
reimplemented.

## Session and transport

Playwright stays on one worker thread. Recommendations are deduplicated and
recent video metadata is bounded. Media URLs and cookies stay on the bridge;
the TV sees bridge URLs. The HTTP relay forwards Range and media headers and
streams bytes without downloading complete videos to disk.

Pairing codes rotate on every bridge restart and are omitted from request logs.
The app stores its bridge address and pairing code in local preferences. They
grant local bridge access only. HTTP is limited to Bonjour names and localhost;
remote connections should terminate HTTPS at a trusted reverse proxy.

## Limits and next verification

The feed JSON shape and CDN requirements can change. The bridge captures
recommendations from Douyin's recommended page and reports redirects to other
pages or guest verification. The relay tries the playback addresses Douyin
supplies in order, preserving the TV's byte range on each request.

On November 29, 2026, the tvOS 27.2 simulator loaded and played a live guest
recommendation through the relay using the visible guest browser. It also
played and automatically advanced local H.264 test clips. Repeat live playback
across more videos and guest sessions. A physical Apple TV check should cover
Local Network permission, remote controls, and Chinese text at viewing distance.

Production distribution additionally needs app icons, accessibility review,
privacy and platform review, and a decision about maintaining the companion
bridge. This repository starts the prototype; it is not a released product.

## Sources inspected

- [Apple tvOS development](https://developer.apple.com/tvos/)
- [Apple AVPlayer](https://developer.apple.com/documentation/avfoundation/avplayer)
- [Apple remote move commands](https://developer.apple.com/documentation/swiftui/view/onmovecommand(perform:))
- [Douyin public guest recommendations](https://www.douyin.com/?recommend=1&from_nav=1)
- [Douyin account-video API documentation](https://open.douyin.com/platform/resource/docs/openapi/video-management/douyin/search-video/account-video-list/)
- [Playwright isolated contexts](https://playwright.dev/python/docs/api/class-browser)
- [Playwright request context cookie behavior](https://playwright.dev/python/docs/api/class-apirequestcontext)
