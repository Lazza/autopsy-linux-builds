#!/usr/bin/env bash
# Install Ubuntu 22.04 build and packaging dependencies.
# Intended to run as root inside container: ubuntu:22.04 (no sudo).
#
# Lean list for zip+SleuthKit builds:
# - Toolchain / fetch: build-essential, autotools, git, curl, wget, zip/unzip, patch, python3
# - Java 21 + Ant: compile Sleuth Kit Java bindings (class major 65); ant-optional
#   for Ant junit task; ca-certificates-java for /etc/ssl/certs/java/cacerts
# - Sleuth Kit forensic -dev libs + testdisk (photorec) + patchelf for AppDir rpaths
# - AppImage packaging tools
#
# Intentionally NOT installed: X11/GTK/Mesa/ALSA, full GStreamer, Autopsy source
# compile stack beyond what Sleuth Kit needs.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

apt-get update

# Install CA certs BEFORE OpenJDK so openjdk postinst does not warn about a
# missing /etc/ssl/certs/java/cacerts.
apt-get install -y --no-install-recommends \
  ca-certificates \
  ca-certificates-java
update-ca-certificates -f || true
if command -v update-ca-certificates-java >/dev/null 2>&1; then
  update-ca-certificates-java -f || true
fi

apt-get install -y --no-install-recommends \
  curl \
  wget \
  git \
  zip \
  unzip \
  file \
  binutils \
  xz-utils \
  patch \
  build-essential \
  autoconf \
  automake \
  libtool \
  pkg-config \
  ant \
  ant-optional \
  junit4 \
  openjdk-21-jdk \
  openjdk-21-jre \
  libafflib-dev \
  libewf-dev \
  libvhdi-dev \
  libvmdk-dev \
  libvslvm-dev \
  libbfio-dev \
  libde265-dev \
  libheif-dev \
  libpq-dev \
  zlib1g-dev \
  libsqlite3-dev \
  testdisk \
  perl \
  patchelf \
  libfuse2 \
  desktop-file-utils \
  librsvg2-bin \
  squashfs-tools \
  python3

update-ca-certificates -f || true
if command -v update-ca-certificates-java >/dev/null 2>&1; then
  update-ca-certificates-java -f || true
fi
if [[ ! -f /etc/ssl/certs/java/cacerts ]]; then
  mkdir -p /etc/ssl/certs/java
  for candidate in /usr/lib/jvm/java-21-openjdk-*/lib/security/cacerts; do
    if [[ -f "${candidate}" ]]; then
      cp -a "${candidate}" /etc/ssl/certs/java/cacerts
      break
    fi
  done
fi
ls -la /etc/ssl/certs/java/cacerts 2>/dev/null || echo "WARNING: java cacerts still missing"

# Prefer Java 21 as the default javac/java for this build.
update-java-alternatives -s "$(update-java-alternatives -l | awk '/java-1.21/ {print $1; exit}')" 2>/dev/null \
  || update-alternatives --set java "$(update-alternatives --list java | grep java-21 | head -1)" \
  || true

java -version
javac -version
ant -version

echo "Dependencies installed."
