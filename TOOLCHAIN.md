# Toolchain

The Apple TV 3 runs armv7 code on iOS 8.4. A current clang can compile it, but
the linker must be the old `ld64-242` from Xcode 6.4: newer linkers emit
binaries that crash in the iOS 8 dyld. The iOS 8.4 SDK is also required.

## What you need

- `clang` (Xcode on macOS, distribution clang on Linux)
- `iPhoneOS8.4.sdk`
- `ld64-242`
- `make`, `tar`, `sha256sum`/`shasum`
- `ldid` for host signing (optional on Linux; sign on the device instead)

Layout used by the Makefile:

```
../toolchain/
├── iPhoneOS8.4.sdk/
└── bin/ld64-242
```

Override with `make TOOLCHAIN=/path/to/toolchain`.

## macOS

Install Xcode, copy `iPhoneOS8.4.sdk` and `ld64-242` from the Xcode 6.4 disk
image into `../toolchain/`, and install `ldid` (Homebrew). Then:

```sh
make RELEASE=1
```

`ld64-242` is an x86_64 binary; on Apple Silicon it needs Rosetta.

## Linux

A cross-compiling clang is enough. Point `TOOLCHAIN` at a directory containing
the iOS 8.4 SDK and `ld64-242`, then:

```sh
make TOOLCHAIN=/path/to/toolchain -j$(nproc)
```

The build cannot sign with `ldid` unless it is installed on the host. This is
fine: copy the unsigned bundle to the Apple TV and run
`/usr/bin/ldid -S JellyfinATV3.frappliance/JellyfinATV3` there.

## Release archive

```sh
make dist
# build/dist/JellyfinATV3-<version>.tar.gz + .sha256
```

`CFBundleShortVersionString` in `App/Resources/Info.plist` supplies the
version. The archive contains an unsigned bundle; the install command in the
README signs it on-device.
