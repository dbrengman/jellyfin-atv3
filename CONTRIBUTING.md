# Contributing

Bug reports, translations and pull requests are welcome.

## Reporting a bug

Please include:

- the Apple TV software version (Settings > General > About);
- the Jellyfin server version and whether it transcodes the item;
- what you did, what you expected, and what happened;
- for playback problems: the file's video/audio codecs and subtitle type;
- the end of the log if you run a debug build
  (`/var/mobile/Library/Caches/JellyfinATV3/plexatv.log`). Remove server
  names, addresses, tokens and personal paths before posting.

## Pull requests

- Build with `make` and test on a real Apple TV 3. There is no simulator for
  BackRow. Mention what you tested in the PR.
- Keep the A5 in mind. Measure with `fpsmeter` and `stallwatch` (see the
  README) when you touch scrolling or screen transitions.
- Wrap every user-visible string in `PXL()` / `PXLF()` and add its English
  translation to `App/Resources/en.lproj/Localizable.strings`.
- Never log or display tokens, API keys or server credentials.
- Code style: plain Objective-C with ARC, Core Animation layers (no UIViews),
  short comments only where the code is not obvious.

## Translations

The source strings are French and live in `PXL()` / `PXLF()` calls. English
translations are in `App/Resources/en.lproj/Localizable.strings`. A new
language needs one `Localizable.strings` file plus two lines in
`Kit/Core/PXLocalize.m`.

## Feature work

Jellyfin v1 deliberately excludes Discover/watchlist, Plex Companion, offline
downloads, music/photos, 4K/HDR and tvOS. Open an issue before large changes so
two people do not write the same feature.
