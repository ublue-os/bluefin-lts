#!/bin/bash
set ${CI:+-x} -euo pipefail

# /*
# Get Kernel Version
# */
KERNEL_SUFFIX=""
KERNEL_NAME="kernel"
KERNEL_VRA="$(rpm -q "$KERNEL_NAME" --queryformat '%{EVR}.%{ARCH}')"
QUALIFIED_KERNEL="$(rpm -qa | grep -P 'kernel-(|'"$KERNEL_SUFFIX"'-)(\d+\.\d+\.\d+)' | sed -E 's/kernel-(|'"$KERNEL_SUFFIX"'-)//' | tail -n 1)"

# /*
### install base server ZFS packages and sanoid dependencies
# The kmod matches the installed kernel (centos-10 or coreos-stable akmods).
# The userspace comes from OpenZFS's own EL10 repo, at the same version as the
# kmod: the coreos-stable userspace is a Fedora build that can link libraries
# CentOS doesn't have, and the centos-10 akmods no longer get updates.
# The repo for the kmod's release series (e.g. 2.4) is used rather than
# "latest", which drops a series once the next one ships.
# The repo is plain HTTP (the HTTPS endpoint resets connections); the repo
# metadata and every package are checked against the vendored OpenZFS signing
# key (7DC7 299D CF7C 7FD9 CD87 701B A599 FD5E 9DB8 4141).
# */
shopt -s nullglob
KMOD_ZFS_RPMS=(/tmp/akmods-zfs-rpms/kmods/zfs/kmod-zfs-"${KERNEL_VRA}"-*.rpm)
shopt -u nullglob
if [[ "${#KMOD_ZFS_RPMS[@]}" -ne 1 ]]; then
    echo "FATAL: expected one kmod-zfs RPM for ${KERNEL_VRA}, found ${#KMOD_ZFS_RPMS[@]}"
    exit 1
fi
ZFS_VERSION="$(rpm -qp --queryformat '%{VERSION}' "${KMOD_ZFS_RPMS[0]}")"

tee /etc/yum.repos.d/openzfs.repo <<EOF
[openzfs]
name=OpenZFS ${ZFS_VERSION%.*} for EL\$releasever
baseurl=http://download.zfsonlinux.org/${ZFS_VERSION%.*}/epel/\$releasever/\$basearch/
enabled=0
gpgcheck=1
repo_gpgcheck=1
gpgkey=file:///run/context/build_scripts/keys/RPM-GPG-KEY-openzfs-key2
EOF

dnf -y install --enablerepo=openzfs \
    "${KMOD_ZFS_RPMS[0]}" \
    "libnvpair3-${ZFS_VERSION}" \
    "libuutil3-${ZFS_VERSION}" \
    "libzfs7-${ZFS_VERSION}" \
    "libzpool7-${ZFS_VERSION}" \
    "python3-pyzfs-${ZFS_VERSION}" \
    "zfs-${ZFS_VERSION}"

rm -f /etc/yum.repos.d/openzfs.repo

# The kmod and the userspace come from different places. Fail the build if
# their ZFS versions ever differ.
ZFS_KMOD_VERSION="$(rpm -q --queryformat '%{VERSION}' kmod-zfs)"
for pkg in zfs libzfs7 libzpool7 libnvpair3 libuutil3 python3-pyzfs; do
    pkg_version="$(rpm -q --queryformat '%{VERSION}' "${pkg}")"
    if [[ "${pkg_version}" != "${ZFS_KMOD_VERSION}" ]]; then
        echo "FATAL: ${pkg} ${pkg_version} does not match kmod-zfs ${ZFS_KMOD_VERSION}"
        exit 1
    fi
done

# /*
# depmod ran automatically with zfs 2.1 but not with 2.2
# */
depmod -a "${KERNEL_VRA}"

# /*
# Load the ZFS module at boot only when a pool is configured.
# The zfs package's modules-load.d/zfs.conf is left commented out on purpose:
# with Secure Boot on and the ublue key not enrolled, the kernel rejects the
# module and systemd-modules-load.service fails on every boot, even for people
# who don't use ZFS. Without pools, zpool and zfs load the module on demand.
# */
tee /usr/lib/systemd/system/ublue-zfs-load-module.service <<'EOF'
[Unit]
Description=Load the ZFS kernel module for configured pools
Documentation=https://github.com/ublue-os/bluefin-lts/issues/2304
DefaultDependencies=no
After=systemd-modules-load.service
Before=zfs-import-cache.service zfs-import-scan.service
ConditionFileNotEmpty=|/etc/zfs/zpool.cache
ConditionPathExists=|/etc/systemd/system/zfs-import.target.wants/zfs-import-scan.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/modprobe zfs

[Install]
WantedBy=zfs-import.target
EOF
systemctl enable ublue-zfs-load-module.service

/usr/bin/dracut --no-hostonly --kver "$QUALIFIED_KERNEL" --reproducible --tmpdir /boot --zstd -v --add ostree -f "/lib/modules/$QUALIFIED_KERNEL/initramfs.img"
