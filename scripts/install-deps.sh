#!/usr/bin/env bash
# Install Ubuntu 22.04 build and packaging dependencies.
# Intended to run as root inside container: ubuntu:22.04 (no sudo).
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates \
  ca-certificates-java \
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
  libssl-dev \
  libxml2-dev \
  testdisk \
  libgstreamer1.0-0 \
  libgstreamer1.0-dev \
  gstreamer1.0-plugins-base \
  gstreamer1.0-plugins-good \
  gstreamer1.0-plugins-bad \
  gstreamer1.0-plugins-ugly \
  gstreamer1.0-libav \
  gstreamer1.0-tools \
  gstreamer1.0-x \
  gstreamer1.0-alsa \
  gstreamer1.0-gl \
  gstreamer1.0-gtk3 \
  gstreamer1.0-pulseaudio \
  libgtk-3-0 \
  libx11-6 \
  libxext6 \
  libxi6 \
  libxrender1 \
  libxtst6 \
  libxxf86vm1 \
  libgl1 \
  libgl1-mesa-glx \
  libasound2 \
  libfuse2 \
  desktop-file-utils \
  librsvg2-bin \
  squashfs-tools \
  python3

# Ensure the JVM trust store exists (openjdk postinst can race without this).
update-ca-certificates -f || true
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

echo "Dependencies installed."
