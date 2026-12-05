FROM docker.io/library/ubuntu:26.10@sha256:29ac5e68db830ab61b7d77c1ffdb78c73f0631de88a5d77bf4399868f64f38dd

ARG DEBIAN_FRONTEND=noninteractive

# Ubuntu's libgudev development package is not co-installable across arm64 and
# amd64 because its shared GIR differs between the two package instances.
# Install the architecture-neutral libinput headers from the native package,
# then expose the amd64 runtime SONAME through the normal linker development
# name without pulling in the conflicting amd64 development package.
# LLVM's libc++ runtime packages also install architecture-colliding versioned
# paths and cannot be co-installed. Extract only the current amd64 runtime
# objects into the multiarch directory used when translated x86_64 products run.
# Collider resolves and downloads this exact package closure on the host. The
# image build never contacts an Ubuntu mirror.
COPY inputs/apt/install/ /tmp/nucleus-apt/install/
COPY inputs/apt/extract/ /tmp/nucleus-apt/extract/
RUN test "$(dpkg --print-architecture)" = arm64 \
    && dpkg --add-architecture amd64 \
    && mkdir -p /tmp/nucleus-empty-apt-sources \
    && apt-get --yes --no-install-recommends \
        -o Acquire::Retries=0 \
        -o Dir::Etc::sourcelist=/dev/null \
        -o Dir::Etc::sourceparts=/tmp/nucleus-empty-apt-sources \
        install /tmp/nucleus-apt/install/*.deb \
    && dpkg --compare-versions "$(pkg-config --modversion vulkan)" ge 1.4 \
    && dpkg --compare-versions \
        "$(PKG_CONFIG_LIBDIR=/usr/lib/x86_64-linux-gnu/pkgconfig pkg-config --modversion vulkan)" \
        ge 1.4 \
    && mkdir -p /tmp/nucleus-amd64-libcxx \
    && for package in \
        /tmp/nucleus-apt/extract/*.deb; do \
        dpkg-deb --extract "$package" /tmp/nucleus-amd64-libcxx; \
    done \
    && libcxx=$(find /tmp/nucleus-amd64-libcxx -type f -name libc++.so.1.0 -print -quit) \
    && libcxxabi=$(find /tmp/nucleus-amd64-libcxx -type f -name libc++abi.so.1.0 -print -quit) \
    && libunwind=$(find /tmp/nucleus-amd64-libcxx -type f -name libunwind.so.1.0 -print -quit) \
    && test -n "$libcxx" \
    && test -n "$libcxxabi" \
    && test -n "$libunwind" \
    && install --mode=0644 "$libcxx" /usr/lib/x86_64-linux-gnu/libc++.so.1.0 \
    && install --mode=0644 "$libcxxabi" /usr/lib/x86_64-linux-gnu/libc++abi.so.1.0 \
    && install --mode=0644 "$libunwind" /usr/lib/x86_64-linux-gnu/libunwind.so.1.0 \
    && ln -s libc++.so.1.0 /usr/lib/x86_64-linux-gnu/libc++.so.1 \
    && ln -s libc++abi.so.1.0 /usr/lib/x86_64-linux-gnu/libc++abi.so.1 \
    && ln -s libunwind.so.1.0 /usr/lib/x86_64-linux-gnu/libunwind.so.1 \
    && ln -s libinput.so.10 /usr/lib/x86_64-linux-gnu/libinput.so \
    && rm -rf \
        /tmp/nucleus-amd64-libcxx \
        /tmp/nucleus-apt \
        /tmp/nucleus-empty-apt-sources

# Apple Container VMs can begin a few hundred milliseconds behind the host
# clock. Meson's 1 ms tolerance then rejects files it just wrote to a host bind
# mount. One second still detects clock errors large enough to cause perpetual
# regeneration while admitting the measured VM startup skew.
RUN sed -i 's/if delta > 0\.001:/if delta > 1.0:/' \
        /usr/lib/python3/dist-packages/mesonbuild/backend/backends.py \
    && grep -Fq 'if delta > 1.0:' \
        /usr/lib/python3/dist-packages/mesonbuild/backend/backends.py

COPY inputs/archives/swift-arm64.tar.gz /tmp/swift.tar.gz
RUN echo '5113532a8a9a915fb492c070270ae56eec9e2519f25f94e4742514320a8276b4  /tmp/swift.tar.gz' \
        | sha256sum --check --strict \
    && mkdir -p /opt/swift \
    && tar --extract --gzip \
        --file /tmp/swift.tar.gz \
        --directory /opt/swift \
        --strip-components=1 \
    && rm -f /tmp/swift.tar.gz \
    && test -x /opt/swift/usr/bin/swift-package \
    && readelf --file-header /opt/swift/usr/bin/swift-package \
        | grep --fixed-strings AArch64 \
    && /opt/swift/usr/bin/swift --version \
        | grep --fixed-strings 'Swift version 6.4.3 (swift-6.4.3-RELEASE)' \
    && LD_LIBRARY_PATH=/opt/swift/usr/lib/swift/linux \
        /opt/swift/usr/bin/swift-package --version \
    && /opt/swift/usr/bin/swiftc -print-target-info \
        | grep --fixed-strings 'aarch64-unknown-linux-gnu'

COPY inputs/archives/cmake-arm64.tar.gz /tmp/cmake.tar.gz
RUN echo 'd18f50f01b001303d21f53c6c16ff12ee3aa45df5da1899c2fe95be7426aa026  /tmp/cmake.tar.gz' \
        | sha256sum --check --strict \
    && mkdir -p /opt/cmake \
    && tar --extract --gzip \
        --file /tmp/cmake.tar.gz \
        --directory /opt/cmake \
        --strip-components=1 \
    && rm -f /tmp/cmake.tar.gz \
    && /opt/cmake/bin/cmake --version \
        | grep --fixed-strings 'cmake version 3.30.2'

ENV PATH=/opt/bun/bin:/opt/node/bin:/opt/cmake/bin:/opt/swift/usr/bin:/usr/lib/ccache:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

COPY inputs/archives/node-arm64.tar.xz /tmp/node.tar.xz
RUN echo '99064162db575e6a4cf77a6c34ea278b41d535808078766ec6ebd833915e872b  /tmp/node.tar.xz' \
        | sha256sum --check --strict \
    && mkdir -p /opt/node \
    && tar --extract --xz --file /tmp/node.tar.xz \
        --directory /opt/node --strip-components=1 \
    && rm -f /tmp/node.tar.xz \
    && /opt/node/bin/node --version | grep --fixed-strings 'v26.14.0'

COPY inputs/archives/bun-arm64.zip /tmp/bun.zip
RUN echo '18656a3bf0ea5641f5796ae4213b75255579a70a0fded2f337933785568cdf84  /tmp/bun.zip' \
        | sha256sum --check --strict \
    && unzip /tmp/bun.zip -d /tmp/bun \
    && install --directory --mode=0755 /opt/bun/bin \
    && install --mode=0755 /tmp/bun/bun-linux-aarch64/bun /opt/bun/bin/bun \
    && rm -rf /tmp/bun /tmp/bun.zip \
    && /opt/bun/bin/bun --version | grep --fixed-strings '1.4.5'

# Android's NDK host tools remain x86_64. The ARM guest executes them through
# the same explicit Intel-translation policy used by the Linux amd64 test lane.
COPY inputs/archives/android-ndk-r30-linux.zip /tmp/android-ndk.zip
RUN echo '753611f410d002cfcd3f3dc2ef49aad532089d3180b436c060a90bf0fcb64df2  /tmp/android-ndk.zip' \
        | sha256sum --check --strict \
    && unzip -q /tmp/android-ndk.zip -d /opt \
    && rm -f /tmp/android-ndk.zip

RUN usermod \
        --login nucleus-build \
        --home /home/nucleus-build \
        --move-home \
        --shell /bin/bash \
        ubuntu \
    && groupmod --new-name nucleus-build ubuntu \
    && usermod \
        --groups '' \
        --comment 'Nucleus Linux Build' \
        nucleus-build

COPY --chmod=0755 entrypoint.sh /usr/local/bin/nucleus-build

USER nucleus-build
WORKDIR /src

ENV ANDROID_NDK_HOME=/opt/android-ndk-r30 \
    CCACHE_COMPILERCHECK=content \
    CCACHE_DIR=/ccache \
    HOME=/home/nucleus-build \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PATH=/opt/bun/bin:/opt/node/bin:/opt/cmake/bin:/opt/swift/usr/bin:/usr/lib/ccache:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    TZ=UTC

ENTRYPOINT ["/usr/local/bin/nucleus-build"]
