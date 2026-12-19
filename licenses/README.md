# Licenses shipped with the Autopsy AppImage

Each AppImage includes the texts under `usr/share/licenses/` for the
components it redistributes:

| Component | License | Directory |
|-----------|---------|-----------|
| Autopsy | Apache License 2.0 | `autopsy/` |
| Sleuth Kit | CPL 1.0 / IBM / Apache / others (see upstream `licenses/`) | `sleuthkit/` |
| Eclipse Temurin OpenJDK 17 | GPLv2 with Classpath Exception | `openjdk/` |
| OpenJFX 17 | GPLv2 with Classpath Exception | `openjfx/` |
| LGPL native pieces (e.g. GStreamer / WebKit via JavaFX media & web) | LGPL-2.1 | `lgpl/` |

The build also copies Autopsy `LICENSE-2.0.txt`, Sleuth Kit's `licenses/`
tree, and the bundled JDK `legal/java.base` notices into the AppDir when
those sources are present.

Corresponding source for GPL/LGPL components is available from the upstream
projects named above. For a written offer covering LGPL/GPL object code in a
specific AppImage build, contact the repository maintainers.
