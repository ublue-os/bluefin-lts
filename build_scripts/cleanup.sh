#!/usr/bin/env bash

set -xeuo pipefail

# Image cleanup
# Specifically called by build.sh

# The compose repos we used during the build are point in time repos that are
# not updated, so we don't want to leave them enabled.
dnf config-manager --set-disabled baseos-compose,appstream-compose

dnf clean all

# systemd's %post runs systemd-machine-id-setup, so any build step that installs
# or updates systemd (257-35 -> 257-41 since lts.20261203) fills the
# empty /etc/machine-id from the base image. Every system installed from the
# image would then share that ID. Ship it empty, as centos-bootc does.
: >/etc/machine-id
test ! -s /etc/machine-id

rm -rf /.gitkeep
find /var -mindepth 1 -delete
find /boot -mindepth 1 -delete
mkdir -p /var /boot

# Make /usr/local writeable
ln -s /var/usrlocal /usr/local

chmod 644 /usr/share/ublue-os/image-info.json

# FIXME: use --fix option once https://github.com/containers/bootc/pull/1152 is merged
bootc container lint --fatal-warnings || true
