# JellyfinATV3

A native **Jellyfin** client for the **Apple TV 3** (A1427 / A1469, Apple TV
Software 7.x, iOS 8.4 underneath). It runs as a normal app on the Apple TV
home screen, talks to a Jellyfin 10.11 server directly, and uses the A5's
hardware H.264 decoder.

This is a fork of [PlexATV3](https://github.com/huguesdelamure/PlexATV3). The
reusable `Kit/` (BackRow bridge + Core Animation widgets) is unchanged; the
Plex client was split into a compatibility facade (`App/Plex/`) and a new
Jellyfin implementation (`App/Jellyfin/`).

> Unofficial project. Not affiliated with or endorsed by Plex, Inc. or the
> Jellyfin project.

## Features

- **Quick Connect** linking: enter the server URL, then approve a 6-digit code
  in Jellyfin → Dashboard → Quick Connect.
- Home shelves for **movies, TV shows and collections**, with posters,
  backdrops and resume progress.
- Library browsing, detail pages, cast, ratings, markers, search and settings.
- **Direct play** for H.264/AAC in MP4/MOV — hardware decoding, seeking,
  resume position and watched state synced with Jellyfin.
- **Server-side HLS transcode** for MKV/HEVC/AC-3/E-AC-3 and other sources the
  A5 cannot decode, with seeking and resume.
- Audio/subtitle selection, burned-in text/bitmap subtitles, next-episode
  autoplay.
- Sign-out and re-link; token and server survive a relaunch.

Out of scope for v1: Discover/watchlist, Plex Companion, offline downloads,
music/photos, 4K/HDR and tvOS.

## Requirements

- Apple TV 3 on Apple TV Software 7.x, jailbroken, with an appliance loader
  for third-party `.frappliance` bundles (beigelist), plus SSH access.
- A Jellyfin **10.11** server reachable from the Apple TV. HTTP is fine.
- About 50 MB of free space in `AppleTV.app/Appliances`.

## Install

A release archive contains `JellyfinATV3.frappliance`. Copy it to the Apple TV,
extract it, sign the binary on-device, and restart the UI:

```sh
scp JellyfinATV3-<version>.tar.gz root@<apple-tv>:/tmp/
ssh root@<apple-tv> 'cd /Applications/AppleTV.app/Appliances \
  && rm -rf JellyfinATV3.frappliance \
  && tar -xzf /tmp/JellyfinATV3-<version>.tar.gz \
  && /usr/bin/ldid -S JellyfinATV3.frappliance/JellyfinATV3 \
  && chown -R root:wheel JellyfinATV3.frappliance \
  && killall AppleTV'
```

The app appears on the home screen as **Jellyfin**. On first launch, enter the
server address and approve the Quick Connect code shown on the TV.

### Uninstall

```sh
ssh root@<apple-tv> 'rm -rf /Applications/AppleTV.app/Appliances/JellyfinATV3.frappliance; killall AppleTV'
```

This only removes the Jellyfin appliance directory. Kodi
(`Kodi.frappliance`), the `.strm`/`.nfo` library in
`/var/mobile/Media/jellyfin/`, and all other packages are left untouched.

## Build

Only needed to modify the app. The build produces an unsigned
`.frappliance`; sign it on the Apple TV with `ldid`. See
[TOOLCHAIN.md](TOOLCHAIN.md) for the SDK/linker details.

### macOS

- A current Xcode (its clang compiles armv7 fine).
- `iPhoneOS8.4.sdk` and `ld64-242` from Xcode 6.4, placed in
  `../toolchain/iPhoneOS8.4.sdk` and `../toolchain/bin/ld64-242`. Newer
  linkers produce armv7 binaries that crash in the iOS 8 dyld. Override with
  `make TOOLCHAIN=/path`.
- `ldid` (Homebrew) for host-side signing.

### Linux

The same Makefile works with a cross-compiling clang plus the SDK and
`ld64-242`:

```sh
make TOOLCHAIN=/path/to/toolchain -j$(nproc)
```

If `ldid` is not installed on the host, the build skips host signing; sign on
the device instead (the install command above does that).

### Build and deploy

```sh
make                                  # debug build (SSH dev channel enabled)
make RELEASE=1                        # release build
make TOOLCHAIN=/path -j8              # Linux cross-build
make dist                             # release archive in build/dist/
```

For `make deploy` and the scripts in `scripts/`, create a `.env`:

```sh
ATV_HOST=192.168.1.20
ATV_USER=root
ATV_SSH_KEY=~/.ssh/atv        # recommended
```

The deploy scripts expect key authentication (`BatchMode=yes`). A manual
copy/sign/restart is always possible with the install command above.

### Debugging

Debug builds poll a command file on the device. `scripts/atv-cmd.sh` appends
commands over SSH:

```sh
scripts/atv-cmd.sh tap right
scripts/atv-cmd.sh fpsmeter
scripts/atv-cmd.sh stallwatch on 50
scripts/atv-cmd.sh servers
scripts/atv-cmd.sh log
```

Logs go to `/var/mobile/Library/Caches/JellyfinATV3/plexatv.log` on the Apple
TV.

## Architecture

- `Kit/`: reusable foundation, independent of Jellyfin/Plex.
  - BackRow bridge: the `AppleTV` binary does not export the BackRow classes,
    so every subclass is created at runtime.
  - Core Animation UI toolkit (shelves, grids, lists, focus, async text).
  - Image cache, fonts, settings, localization, debug channel.
- `App/Jellyfin/`: API client (`JFClient`), DTO → `PXItem` mapping
  (`JFModel`), images, ratings and track choices.
- `App/Plex/`: compatibility facade kept so the existing screens compile
  unchanged (`PXServer`, `PXPlex`, `PXItem`, playback decisions).
- `App/Screens/`: home, libraries, detail pages, search, player, settings.
- `App/UI/`: poster/ambient layers, cast row, keyboard layouts.
- `scripts/`: deploy, SSH and debug helpers.

## Compatibility and limits

See [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) for the full matrix.

| Constraint | Consequence |
|---|---|
| H.264 decoder only, up to 1080p30 | HEVC, AV1, VC-1, MPEG-2, 4K and 1080p60 are transcoded by Jellyfin to H.264 1080p. |
| AAC audio; AC-3 stalls AVPlayer on this device | AC-3/E-AC-3/DTS/TrueHD/FLAC 5.1 are transcoded to stereo AAC. No passthrough/Atmos. |
| Bitmap/PGS subtitles | Burned into the video by Jellyfin; text subtitles can be delivered as text or burned in. |
| 512 MB RAM, single-core A5 | Images are decoded off the main thread at display size; UI is Core Animation only. |
| No HDR output | HDR sources need server tone mapping. |
| Jellyfin box sets have no server-side image | Collection cards use the normal placeholder with the collection title. |

The project is tested on an `AppleTV3,2` running Apple TV Software 7.9
(iOS 8.4.4) against Jellyfin 10.11.11.

## Contributing

Bug reports, translations and pull requests are welcome. Please read
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT. See [LICENSE](LICENSE), which retains the original PlexATV3 copyright and
adds the Jellyfin port. The Inter typeface in `Kit/Resources/Fonts` is under the
SIL Open Font License 1.1.
