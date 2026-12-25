# Autopsy AppImages for Linux

[Autopsy](https://www.autopsy.com) is an open-source digital forensics platform for analyzing disk images, file systems, and other evidence. It is built on The Sleuth Kit and is maintained by Sleuth Kit Labs.

This repository builds unofficial Linux AppImages of Autopsy for amd64 and arm64. Each AppImage is a single file you can download and run. The builds target glibc 2.35, so they run on Ubuntu 22.04 and other distributions with a compatible C library.

> [!WARNING]
> This is not an official Autopsy repository. These builds are maintained by [Andrea Lazzarotto](https://andrealazzarotto.com).

![Autopsy 4.23.1 with a case open on Geck.O.S. (Debian 13 arm64)](./.github/pictures/screenshot.png)

_Autopsy 4.23.1 running from a single AppImage on Geck.O.S. (Debian 13 arm64). The open case uses a public sample disk image._

## Downloads

Prebuilt AppImages for amd64 and arm64 are on the [releases page](https://github.com/Lazza/autopsy-linux-builds/releases).

## Approach

Compile **Sleuth Kit** from source, download the **official Autopsy ZIP**, swap
in the source-built JNI jars, and on arm64 install aarch64 OpenJFX natives
under the `javafx-*-17.0.14-ea2-linux.jar` names Autopsy loads. Then strip
Windows-only payload and bundle **Temurin OpenJDK 21**.

| Artifact | Architecture |
|----------|--------------|
| `Autopsy-<version>-amd64.AppImage` | x86_64 |
| `Autopsy-<version>-arm64.AppImage` | aarch64 |

## Versions

Pinned in [`config/versions.env`](config/versions.env):

- Autopsy **4.23.1** (official ZIP)
- Sleuth Kit **4.15.0** (source-built)
- OpenJDK **21** (Temurin)
- OpenJFX **17.0.14-ea+2** (from ZIP; arm64 aarch64 natives installed as `ea2-linux` jars)

## How to build (GitHub Actions)

1. Open **Actions → Build Autopsy AppImage**.
2. Run **workflow_dispatch** (optionally override versions).
3. Download artifacts `autopsy-appimage-amd64` and `autopsy-appimage-arm64`.

Jobs run on `ubuntu-24.04` / `ubuntu-24.04-arm` inside `ubuntu:22.04` so
binaries link against glibc 2.35. `APPIMAGE_EXTRACT_AND_RUN=1` is set because
FUSE is usually unavailable.

## Layout

```text
config/versions.env
.github/workflows/build-appimage.yml
scripts/build.sh              # shared entrypoint (amd64 + arm64)
scripts/install-deps.sh
scripts/build-sleuthkit.sh    # aarch64 JNI packaging fix
scripts/fetch-autopsy-zip.sh  # official release ZIP
scripts/patch-autopsy-hidpi.sh  # 192 DPI uiScale instead of GDK_SCALE
scripts/swap-libs.sh          # TSK jars + OpenJFX arch swap
scripts/brand-about.sh        # About window AppImage credit
scripts/strip-windows.sh
scripts/bundle-runtime.sh     # Temurin 21 + .so deps
scripts/patch-regripper-perl.sh  # Recent Activity uses AppImage perl
scripts/package-appimage.sh
scripts/check-glibc.sh
patches/sleuthkit/
appimage/
licenses/                     # one markdown note per bundled component
LICENSE.md                    # MIT, build scripts in this repository
```

## Local / container build

```bash
docker run --rm -it -v "$PWD:/src" -w /src ubuntu:22.04 \
  bash -lc 'export ARCH=$(uname -m | sed "s/x86_64/amd64/;s/aarch64/arm64/") BUILD_ROOT=/build APPIMAGE_EXTRACT_AND_RUN=1
            apt-get update && apt-get install -y ca-certificates
            ./scripts/build.sh'
```

Scripts must not use `sudo` (container runs as root).

## Design notes

- These builds start from the official Autopsy ZIP. Autopsy itself is not recompiled. Its modules are Java 17 bytecode and run on the bundled Java 21 runtime.
- The About window adds a Linux AppImage credit by extracting `LBL_Copyright` from the official Core module jar and writing the updated HTML back into that unsigned jar. Autopsy reads the About text from the Core jar itself.
- Sleuth Kit is compiled from source for each architecture, including the JNI library Autopsy loads. The Java bindings are compiled with JDK 21.
- Each AppImage bundles Temurin OpenJDK 21, so the host does not need a system Java install.
- On arm64, the OpenJFX libraries from the ZIP are replaced with aarch64 natives, installed under the `javafx-*-17.0.14-ea2-linux.jar` names Autopsy loads.
- The 7-Zip binding used by Embedded File Extractor is replaced on both architectures with 7-Zip-JBinding 23.01-2.2. The official ZIP ships 9.20, which has no aarch64 native library. The replacement includes both Linux amd64 and Linux arm64 natives.
- PhotoRec and TestDisk are shipped inside the AppImage, because Autopsy's Unix setup looks for PhotoRec on the path. Their shared libraries, including `libjpeg.so.8`, `libntfs-3g.so.89`, and `libcom_err.so.2`, are copied into `usr/lib`. The binaries use an `$ORIGIN/../lib` rpath, and the bundled libraries use `$ORIGIN`, so a direct `./usr/bin/photorec` loads those copies.
- Perl, `libcrypt.so.1`, and the Perl module directories are shipped for the Recent Activity module, which uses RegRipper. Autopsy 4.23.1 looks for `/usr/bin/perl`, so the Recent Activity jar is patched to search `PATH` first and pick up the AppImage interpreter.
- Native libraries needed by Sleuth Kit, including those for EWF, AFF, VMDK, and VHDI images, are bundled so the AppImage does not depend on the host packages.
- Windows-only programs and libraries from the official ZIP are removed.
- AppRun writes Solr logs and the Solr pid file under `~/.cache/autopsy/`, because the AppImage filesystem is read-only.
- The AppImage uses the FlatLaf light theme.
- Each AppImage carries `usr/share/licenses/*.md` with the component name, version, SPDX license identifier, and a clickable upstream URL.

## License

Build scripts in this repository are MIT; see [`LICENSE.md`](LICENSE.md).
Autopsy, Sleuth Kit, OpenJDK, OpenJFX, Solr, Tika, NetBeans, Testdisk, Perl,
and other bundled components remain under their own licenses. Notes (name,
version, license, URL) live in [`licenses/`](licenses/).
