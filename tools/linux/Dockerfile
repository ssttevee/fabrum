# Linux development image for fabrum: GTK 4, X11 and Wayland test tools, Zig.
# Build: tools/linux/run.sh --build   (the run script builds it when missing)
FROM ubuntu:24.04

ARG ZIG_VERSION=0.17.0
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl xz-utils git build-essential pkg-config \
        libgtk-4-dev \
        xvfb xauth xdotool x11-utils x11-apps \
        weston \
        sway wtype grim wayland-utils \
        ibus ibus-gtk4 \
        dbus dbus-x11 at-spi2-core python3 python3-pyatspi \
        adwaita-icon-theme fonts-dejavu-core mesa-utils libgl1-mesa-dri \
    && rm -rf /var/lib/apt/lists/*

# The official tarball for the CPU of the image, checked against its SHA-256.
ARG ZIG_SHA256_X86_64=1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026
ARG ZIG_SHA256_AARCH64=9e8d11661d4ae3bd57702a3832781e23ad151dde5798e16a5ccd503f65234ff8
RUN set -eu; \
    arch="$(uname -m)"; \
    case "$arch" in \
        x86_64) sha="$ZIG_SHA256_X86_64" ;; \
        aarch64) sha="$ZIG_SHA256_AARCH64" ;; \
        *) echo "unsupported CPU: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/zig-${arch}-linux-${ZIG_VERSION}.tar.xz" -o /tmp/zig.tar.xz; \
    echo "$sha  /tmp/zig.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm /tmp/zig.tar.xz; \
    ln -s /opt/zig/zig /usr/local/bin/zig; \
    zig version

ENV GSK_RENDERER=cairo \
    LIBGL_ALWAYS_SOFTWARE=1 \
    NO_AT_BRIDGE=0 \
    XDG_RUNTIME_DIR=/tmp/xdg-runtime \
    HOME=/tmp/home

WORKDIR /work
