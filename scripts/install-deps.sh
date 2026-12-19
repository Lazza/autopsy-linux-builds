#!/usr/bin/env bash
# Install Ubuntu 22.04 build and packaging dependencies.
# Intended to run as root inside container: ubuntu:22.04 (no sudo).
#
# What we install and why (keep this list lean):
# - Toolchain / fetch: build-essential, autotools, git, curl, wget, zip, patch, python3
# - Java 17 + Ant: compile Autopsy and Sleuth Kit Java (class major 61); ant-optional
#   for Ant junit task; ca-certificates-java for /etc/ssl/certs/java/cacerts
# - Sleuth Kit / Autopsy native forensic libs (matches autopsy install_prereqs_ubuntu.sh):
#   libewf-dev (jammy 20140807 = legacy API Autopsy expects), libafflib-dev,
#   libvhdi-dev, libvmdk-dev, libvslvm-dev, libheif-dev, libde265-dev, libpq-dev,
#   zlib1g-dev, libsqlite3-dev, testdisk (photorec)
# - libbfio-dev: common libyal I/O layer pulled by ewf/vhdi/vmdk/vslvm; explicit so
#   the AppImage can ship matching .so files
# - AppImage packaging: file, binutils (glibc audit), libfuse2, squashfs-tools,
#   desktop-file-utils, librsvg2-bin
#
# Intentionally NOT installed for the AppImage *build*:
# - X11 / GTK / Mesa / ALSA stacks (Flatpak ships a GUI runtime; we do not)
# - Full GStreamer plugin sets (Autopsy media viewing is a host/runtime concern;
#   not required to compile or package a headless-capable AppImage)
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

apt-get update

# Install CA certs (and the Java trust-store helper) BEFORE OpenJDK so the
# openjdk-17 postinst does not warn about a missing /etc/ssl/certs/java/cacerts.
apt-get install -y --no-install-recommends \
  ca-certificates \
  ca-certificates-java
update-ca-certificates -f || true
# ca-certificates-java normally creates the store; seed an empty one if needed
# so OpenJDK's postinst has a path to update.
if [[ ! -f /etc/ssl/certs/java/cacerts ]]; then
  mkdir -p /etc/ssl/certs/java
  # keytool-compatible empty store is created by ca-certificates-java's
  # postinst on a normal install; if it was skipped, touch a placeholder and
  # let OpenJDK / update-ca-certificates-java rewrite it.
  if command -v update-ca-certificates-java >/dev/null 2>&1; then
    update-ca-certificates-java -f || true
  fi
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
  openjdk-17-jdk \
  openjdk-17-jre \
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
  libfuse2 \
  desktop-file-utils \
  librsvg2-bin \
  squashfs-tools \
  python3

# Re-run after OpenJDK so the JVM store is definitely present.
update-ca-certificates -f || true
if command -v update-ca-certificates-java >/dev/null 2>&1; then
  update-ca-certificates-java -f || true
fi
if [[ ! -f /etc/ssl/certs/java/cacerts ]]; then
  mkdir -p /etc/ssl/certs/java
  for candidate in /usr/lib/jvm/java-17-openjdk-*/lib/security/cacerts; do
    if [[ -f "${candidate}" ]]; then
      cp -a "${candidate}" /etc/ssl/certs/java/cacerts
      break
    fi
  done
fi
ls -la /etc/ssl/certs/java/cacerts 2>/dev/null || echo "WARNING: java cacerts still missing"

# Ensure Java 17 is the default javac/java for this build.
update-java-alternatives -s "$(update-java-alternatives -l | awk '/java-1.17/ {print $1; exit}')" 2>/dev/null \
  || update-alternatives --set java "$(update-alternatives --list java | grep java-17 | head -1)" \
  || true

java -version
javac -version
ant -version

# Reclaim apt package caches (runners are disk-tight on amd64).
apt-get clean || true
rm -rf /var/lib/apt/lists/* || true

echo "Dependencies installed."
