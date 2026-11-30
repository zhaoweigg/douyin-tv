# TV interface

The primary job is watching Douyin's anonymous recommendations from the sofa.
No Douyin account, curated list, or creator subscriptions are required.

Palette: deep blue `#131D2C`, slate `#283A50`, white `#F3F7FC`,
sea glass `#89D9CF`, and muted gray `#AAB9CA`. System rounded display type
and standard SF body type retain legibility at television distance.

The video is the focal point. A quiet left rail carries the title, creator,
and previous/play/next controls. Portrait videos preserve their full frame;
landscape videos can use the full screen. Focus uses the native tvOS effect.

```
Douyin TV                                      Guest recommendations

For you                 ┌──────────────────────────────────────┐
No account needed.      │                                      │
                        │             video                    │
Creator                 │                                      │
Title                   │                                      │
                        └──────────────────────────────────────┘
Previous / Play / Next                     Full screen
Connect bridge                                Settings
```

The initial plan used a playlist library. The confirmed requirement is an
anonymous recommendation feed, so the interface now centers continuous viewing
and keeps connection settings out of the normal playback path.
