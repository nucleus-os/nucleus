FROM docker.io/library/ubuntu:26.10@sha256:29ac5e68db830ab61b7d77c1ffdb78c73f0631de88a5d77bf4399868f64f38dd

COPY --chmod=0755 resolve-apt-packages.sh /usr/local/bin/resolve-chromium-apt-packages
