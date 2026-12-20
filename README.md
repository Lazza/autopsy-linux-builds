# autopsy-linux-builds

On-demand GitHub Actions workflows that build **Autopsy AppImages** for
**amd64** and **arm64**, targeting glibc **2.35** (Ubuntu 22.04).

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
scripts/swap-libs.sh          # TSK jars + OpenJFX arch swap
scripts/strip-windows.sh
scripts/bundle-runtime.sh     # Temurin 21 + .so deps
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

- Sleuth Kit Java bindings are compiled with JDK 21 (class major **65**).
- Autopsy itself is **not** recompiled; modules in the ZIP are Java 17 and run on 21.
- AppRun sets `SOLR_LOGS_DIR` and `SOLR_PID_DIR` under the user cache so Solr can start from a read-only AppImage.
- Each AppImage carries `usr/share/licenses/*.md` with the component name,
  version, SPDX license identifier, and a clickable upstream URL.

## License

Build scripts in this repository are MIT; see [`LICENSE.md`](LICENSE.md).
Autopsy, Sleuth Kit, OpenJDK, OpenJFX, Solr, Tika, NetBeans, Testdisk, Perl,
and other bundled components remain under their own licenses. Notes (name,
version, license, URL) live in [`licenses/`](licenses/).
