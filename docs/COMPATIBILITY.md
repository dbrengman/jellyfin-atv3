# Compatibility

Tested target: **Apple TV 3 (`AppleTV3,2`)**, Apple TV Software 7.9
(iOS 8.4.4), Jellyfin **10.11.11**.

## Supported in v1

| Area | Status |
|---|---|
| Quick Connect linking, saved server/token | Works; survives relaunch |
| Home shelves | Movies, TV shows, collections |
| Library browsing | Movies, shows, seasons, episodes, box sets |
| Detail pages | Artwork, summary, cast, ratings, resume offset, markers, extras |
| Search | Movies, shows, episodes and other Jellyfin item types returned by `/hubs/search` |
| Settings | Server, quality cap, audio/subtitle language and mode, sign-out |
| Direct play | H.264/AAC in MP4/MOV; seek, resume, watched state |
| HLS transcode | Server-side H.264/AAC for other codecs/containers; seek and resume |
| Tracks | Audio and subtitle choice; text/bitmap subtitles burned in |
| Next episode | End-of-episode offer and autoplay |
| Cleanup | Transcode stopped and partial segments removed on exit |

## Hardware limits

| Constraint | Consequence |
|---|---|
| H.264 decoder only, 1080p30 | HEVC, AV1, VC-1, MPEG-2, 4K and 1080p60 are transcoded to H.264 1080p. |
| AAC audio; AC-3 stalls AVPlayer | AC-3/E-AC-3/DTS/TrueHD/FLAC 5.1 are transcoded to stereo AAC. |
| No HDR output | HDR sources need tone mapping on the server. |
| 512 MB RAM, single-core A5 | Image cache and UI are sized for this; no 4K or high-frame-rate UI. |
| Jellyfin box sets have no images | Collection cards use a title-only placeholder. |

## Out of scope

- Discover / watchlist
- Plex Companion / GDM
- Offline downloads
- Music and photos (code is retained but not part of the v1 UI flow)
- 4K/HDR and tvOS
