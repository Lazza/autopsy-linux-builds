# autopsy-linux-builds

On-demand GitHub Actions workflows that build **Autopsy AppImages** for
**amd64** and **arm64**, targeting glibc **2.35** (Ubuntu 22.04).

## What you get

| Artifact | Architecture |
|----------|--------------|
| `Autopsy-<version>-amd64.AppImage` | x86_64 |
| `Autopsy-<version>-arm64.AppImage` | aarch64 |

Each AppImage is source-built (Sleuth Kit + Autopsy), ships **Temurin OpenJDK 17**
and matching **OpenJFX 17** natives, and keeps native code within the glibc 2.35
floor.

## Versions

Pinned in [`config/versions.env`](config/versions.env):

- Autopsy **4.23.1**
- Sleuth Kit **4.15.0**
- OpenJDK **17.0.21.1+2** (Temurin)
- OpenJFX **17.0.14-ea+2** (Autopsy CoreLibs pin)
- Apache Solr **8.11.1**, Apache Tika **3.0.0**, Apache NetBeans **15**
- Testdisk **7.1**, Perl **5.34.0**

## How to build (GitHub Actions)

1. Open **Actions → Build Autopsy AppImage**.
2. Run **workflow_dispatch** (optionally override versions).
3. Download artifacts `autopsy-appimage-amd64` and `autopsy-appimage-arm64`.

Jobs run on `ubuntu-24.04` / `ubuntu-24.04-arm` inside `container: ubuntu:22.04`
so binaries link against glibc 2.35. Build tools are installed in the container
each run (no custom image yet). `APPIMAGE_EXTRACT_AND_RUN=1` is set because
FUSE is usually unavailable.

## Layout

```text
config/versions.env
.github/workflows/build-appimage.yml
scripts/build.sh              # shared entrypoint (amd64 + arm64)
scripts/install-deps.sh
scripts/build-sleuthkit.sh    # includes aarch64 JNI packaging fix
scripts/build-autopsy.sh
scripts/bundle-runtime.sh     # Temurin + OpenJFX + .so deps
scripts/package-appimage.sh
scripts/check-glibc.sh
patches/sleuthkit/
appimage/
licenses/                 # one markdown file per bundled component
LICENSE.md                # MIT, build scripts only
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

- Java compile uses OpenJDK 17; the build **fails** if Autopsy / Sleuth Kit jars
  are not class-file major **61**.
- Sleuth Kit upstream `build-unix.xml` does not install JNI under
  `NATIVELIBS/aarch64/linux/`; `build-sleuthkit.sh` patches that for arm64.
- Autopsy loads OpenJFX as `javafx-<module>-17.0.14-ea2-linux.jar`. On arm64
  the aarch64 natives are installed under those names. The build fails unless
  `javafx-graphics-17.0.14-ea2-linux.jar` contains `libglass.so` for the
  target architecture.
- `AppRun` points `SOLR_LOGS_DIR` and `SOLR_PID_DIR` at the user cache so Solr
  can start from a read-only AppImage mount.
- Each AppImage ships one markdown file per bundled component under
  `usr/share/licenses/`. Each file lists the component name, the version
  used, the SPDX license identifier, and a clickable lookup URL.

## License

Build scripts in this repository are MIT; see [`LICENSE.md`](LICENSE.md).
Autopsy, Sleuth Kit, OpenJDK, OpenJFX, and the other bundled components keep
their own licenses. Look them up from the markdown files in
[`licenses/`](licenses/).
