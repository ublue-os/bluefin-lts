#!/usr/bin/env bash

set -xeuo pipefail

# Image cleanup
# Specifically called by build.sh

# Dirty Wrap (CVE-2026-145930) stopgap: the tls rule must be in the final
# initramfs, or a NIC driver it loads brings tls in before the rule applies.
# This runs after the last dracut of every variant (26-packages-post.sh, and
# x86_64/20-zfs.sh and gdx/20-nvidia.sh where they apply). Every initramfs in
# the image must have it, and there must be one.
initramfs_found=0
for img in /usr/lib/modules/*/initramfs.img; do
    [[ -e "$img" ]] || continue
    initramfs_found=1
    lsinitrd -f usr/lib/modprobe.d/dirtywrap.conf "$img" | grep -x 'install tls /bin/false' >/dev/null
done
test "$initramfs_found" -eq 1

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
