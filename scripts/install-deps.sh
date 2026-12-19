#!/usr/bin/env bash
# Install Ubuntu 22.04 build and packaging dependencies.
# Intended to run as root inside container: ubuntu:22.04 (no sudo).
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates \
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
  libde265-dev \
  libheif-dev \
  libpq-dev \
  zlib1g-dev \
  libsqlite3-dev \
  testdisk \
  libgstreamer1.0-0 \
  gstreamer1.0-plugins-base \
  gstreamer1.0-plugins-good \
  gstreamer1.0-plugins-bad \
  gstreamer1.0-libav \
  gstreamer1.0-tools \
  gstreamer1.0-x \
  gstreamer1.0-gtk3 \
  libfuse2 \
  desktop-file-utils \
  librsvg2-bin \
  squashfs-tools \
  python3

# Ensure Java 17 is the default javac/java for this build.
update-java-alternatives -s "$(update-java-alternatives -l | awk '/java-1.17/ {print $1; exit}')" 2>/dev/null \
  || update-alternatives --set java "$(update-alternatives --list java | grep java-17 | head -1)" \
  || true

java -version
javac -version
ant -version

echo "Dependencies installed."
