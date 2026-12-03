#!/usr/bin/env bash

set -xeuo pipefail

# GNOME_VERSION picks the desktop stack: 50 (default) or 49 (rollback). This is
# the first script that reads it. Every later check is "== 50 or else 49", so a
# typo would silently build the 49 rollback. Fail here instead.
case "${GNOME_VERSION:-50}" in
    49|50) ;;
    *) echo "FATAL: GNOME_VERSION must be 49 or 50, got '${GNOME_VERSION}'"; exit 1 ;;
esac

ARCH=$(uname -m)

# Enable the same compose repos during our build that the centos-bootc image
# uses during its build.  This avoids downgrading packages in the image that
# have strict NVR requirements.
# Keep this before the first dnf transaction. The base image comes from a newer
# compose than the public mirrors often carry, and the group installs below would
# otherwise pull older subpackages and downgrade what the base image ships
# (nftables 1.1.7 -> 1.1.5 against libnftnl 1.3.2 broke nft and firewalld).
curl --retry 3 -Lo "/etc/yum.repos.d/compose.repo" "https://gitlab.com/redhat/centos-stream/containers/bootc/-/raw/c${MAJOR_VERSION_NUMBER}s/cs.repo"
sed -i \
	-e "s@- (BaseOS|AppStream)@& - Compose@" \
	-e "s@\(baseos\|appstream\)@&-compose@" \
	/etc/yum.repos.d/compose.repo
# composes.stream.centos.org only keeps about two weeks of composes, and the one
# cs.repo pins gets pruned whenever it isn't bumped in time (20261113.0 went 404
# and failed every build). Then use the newest production compose instead of
# the mirrors: it is newer than the base image, so it can't downgrade anything.
# Pin its COMPOSE_ID rather than the latest-CentOS-Stream link so BaseOS and
# AppStream stay on one compose for the whole build. Only a 404 means pruned;
# on any other failure keep the pin and let dnf report it.
COMPOSE_BASE="https://composes.stream.centos.org/stream-${MAJOR_VERSION_NUMBER}/production"
COMPOSE_URL=$(sed -n "s@^baseurl=\(${COMPOSE_BASE}/[^/]*\)/compose/BaseOS/.*@\1@p" /etc/yum.repos.d/compose.repo | head -1)
if [[ -n "${COMPOSE_URL}" ]] && [[ "$(curl --retry 3 -sSLo /dev/null -w '%{http_code}' "${COMPOSE_URL}/compose/BaseOS/${ARCH}/os/repodata/repomd.xml")" == "404" ]]; then
    LATEST_COMPOSE=$(curl --retry 3 --proto '=https' --proto-redir '=https' -fsSL "${COMPOSE_BASE}/latest-CentOS-Stream/COMPOSE_ID")
    # This goes into the sed script below, so only accept a well-formed compose ID.
    if [[ ! "${LATEST_COMPOSE}" =~ ^CentOS-Stream-${MAJOR_VERSION_NUMBER}-[0-9]{8}\.[0-9]+$ ]]; then
        echo "FATAL: unexpected COMPOSE_ID from ${COMPOSE_BASE}/latest-CentOS-Stream"
        exit 1
    fi
    echo "WARNING: pinned compose ${COMPOSE_URL##*/} is gone, using ${LATEST_COMPOSE}"
    sed --sandbox -i "s@${COMPOSE_URL}/@${COMPOSE_BASE}/${LATEST_COMPOSE}/@" /etc/yum.repos.d/compose.repo
fi
cat /etc/yum.repos.d/compose.repo

# This is the base for a minimal GNOME system on CentOS Stream.

# This thing slows down downloads A LOT for no reason
dnf remove -y subscription-manager
dnf -y install 'dnf-command(versionlock)'

/run/context/build_scripts/scripts/kernel-swap.sh

if [[ "${GNOME_VERSION:-50}" == "50" ]]; then
    # GNOME 50 COPR (default)
    dnf copr enable -y "jreilly1821/c10s-gnome-50"
    # libjxl 0.11 in this COPR has a different ABI than EPEL's 0.10, which breaks
    # epel-multimedia's libavcodec (needs libjxl.so.0.10).  Exclude it so EPEL wins.
    # avahi: the COPR's 0.9~rc2-8 is a stale mass rebuild that outranks CentOS's
    # 0.9~rc2-7.el10 but lacks its security fixes. avahi-daemon is enabled and
    # LAN-facing, so take it from CentOS. Nothing in the COPR needs the -8 build.
    GNOME50_REPO=$(find /etc/yum.repos.d/ -name "*jreilly1821*gnome-50*" | head -1)
    echo "exclude=libjxl* avahi*" >> "${GNOME50_REPO}"

    # These upgrades MUST happen before the GNOME group install.
    # - glib2: EL10 ships 2.80.x; GNOME 49/50 require newer API symbols.
    # - fontconfig: COPR pango 1.57+ links FcConfigSetDefaultSubstitute (added in
    #   fontconfig 2.17.0); EL10 base ships 2.15.0 — causes a symbol lookup error
    #   at gnome-shell startup.
    # - selinux-policy: COPR 43.x is required for GDM 49/50 userdb varlink socket
    #   architecture; EL10 base 42.x lacks the necessary policy rules.
    # - gnutls: newer glib2 from COPR may depend on gnutls symbols not in base.
    dnf -y install --setopt=tsflags=noscripts selinux-policy selinux-policy-targeted gnutls
    dnf -y install glib2 fontconfig
else
    # GNOME 49 COPR (rollback only: GNOME_VERSION=49 / gnome-version: "49").
    # Kept for one release after the switch to GNOME 50; drop this branch, the
    # gnome-shell pin below and the mutter pin together in a follow-up.
    dnf copr enable -y "jreilly1821/c10s-gnome-49"
    # gdk-pixbuf2 2.44.5 in this COPR has no built-in image format loaders (PNG,
    # JPEG, SVG, etc.) and ships no -modules subpackage.  Exclude it so the base
    # EL10 gdk-pixbuf2 (2.42.x, with working built-in loaders) is kept — otherwise
    # gnome-shell cannot decode most icon files.
    GNOME49_REPO=$(find /etc/yum.repos.d/ -name "*jreilly1821*gnome-49*" | head -1)
    echo "exclude=gdk-pixbuf2*" >> "${GNOME49_REPO}"

    # These upgrades MUST happen before the GNOME group install.
    # - glib2: EL10 ships 2.80.x; GNOME 49/50 require newer API symbols.
    # - fontconfig: COPR pango 1.57+ links FcConfigSetDefaultSubstitute (added in
    #   fontconfig 2.17.0); EL10 base ships 2.15.0 — causes a symbol lookup error
    #   at gnome-shell startup.
    # - selinux-policy: COPR 43.x is required for GDM 49/50 userdb varlink socket
    #   architecture; EL10 base 42.x lacks the necessary policy rules.
    # - gobject-introspection / gjs: glib2 2.84+ ships both libgirepository-1.0
    #   and libgirepository-2.0. If only one is upgraded, both get loaded and
    #   double-registering GIRepository crashes gnome-shell at startup.
    # - gnutls: newer glib2 from COPR may depend on gnutls symbols not in base.
    dnf -y install --setopt=tsflags=noscripts selinux-policy selinux-policy-targeted gnutls
    dnf -y install glib2 fontconfig gobject-introspection gjs

    # gnome-shell MUST come from this COPR, never from CentOS AppStream.
    # The COPR build is linked against libgirepository-2.0 (matching the COPR
    # gjs/glib2 above) and stubs out GnomeQR, which has no typelib on EL10/EPEL10.
    # CS10 AppStream's gnome-shell (49.10-1.el10 and later) links
    # libgirepository-1.0 and hard-imports GnomeQR-4.0, so GNOME Shell dies at
    # startup ("Typelib file for namespace 'GnomeQR' not found") and GDM loops.
    # Its higher version beats the COPR's 49.5-100, so install an exact COPR build.
    #
    # Pinned to a known-good build, not "newest in the COPR": it must match the
    # mutter pin below (MUTTER_GOOD). If the COPR drops or replaces this build the
    # build fails here, and both pins get bumped together.
    # Drop this pin together with the GNOME 49 rollback path.
    GNOME_SHELL_GOOD="49.5-100.el${MAJOR_VERSION_NUMBER}gnomeqr.el${MAJOR_VERSION_NUMBER}"
    GNOME49_REPO_ID="copr:copr.fedorainfracloud.org:jreilly1821:c10s-gnome-49"
    if [[ "$(dnf -q repoquery --repo "${GNOME49_REPO_ID}" --qf '%{version}-%{release}' "gnome-shell-${GNOME_SHELL_GOOD}")" != "${GNOME_SHELL_GOOD}" ]]; then
        echo "FATAL: gnome-shell-${GNOME_SHELL_GOOD} is not available in ${GNOME49_REPO_ID}; bump GNOME_SHELL_GOOD and MUTTER_GOOD together"
        exit 1
    fi
    GNOME_SHELL_PKG="gnome-shell-${GNOME_SHELL_GOOD}"
fi

# The COPR selinux-policy overwrites rpm-ostree's subs_dist fix
sed -i 's|^/var/home[[:space:]]\+/home$|/home /var/home|' /etc/selinux/targeted/contexts/files/file_contexts.subs_dist

# Please, dont remove this as it will break everything GNOME related
dnf versionlock add glib2 fontconfig

# This fixes a lot of skew issues on GDX because kernel-devel wont update then
dnf versionlock add kernel kernel-devel kernel-devel-matched kernel-core kernel-modules kernel-modules-core kernel-modules-extra kernel-uki-virt

dnf -y install "https://dl.fedoraproject.org/pub/epel/epel-release-latest-${MAJOR_VERSION_NUMBER}.noarch.rpm"
dnf config-manager --set-enabled crb

# Multimidia codecs
dnf config-manager --add-repo=https://negativo17.org/repos/epel-multimedia.repo
dnf config-manager --set-disabled epel-multimedia
dnf -y install --enablerepo=epel-multimedia \
	ffmpeg libavcodec @multimedia gstreamer1-plugins-{bad-free,bad-free-libs,good,base} lame{,-libs} libjxl ffmpegthumbnailer

# `dnf group info Workstation` without GNOME
dnf group install -y --nobest \
	-x rsyslog* \
	-x cockpit \
	-x cronie* \
	-x crontabs \
	-x PackageKit \
	-x PackageKit-command-not-found \
	"Common NetworkManager submodules" \
	"Core" \
	"Fonts" \
	"Guest Desktop Agents" \
	"Hardware Support" \
	"Printing Client" \
	"Standard" \
	"Workstation product core"

# Minimal GNOME group. ("Multimedia" adds most of the packages from the GNOME group. This should clear those up too.)
# In order to reproduce this, get the packages with `dnf group info GNOME`, install them manually with dnf install and see all the packages that are already installed.
# Other than that, I've removed a few packages we didnt want, those being a few GUI applications.
dnf -y install \
	-x PackageKit \
	-x PackageKit-command-not-found \
	-x gnome-software-fedora-langpacks \
	-x gnome-extensions-app \
	-x gnome-software \
	"NetworkManager-adsl" \
	"adwaita-fonts-all" \
	"centos-backgrounds" \
	"dbus-daemon" \
	"gdm" \
	"gnome-bluetooth" \
	"gnome-color-manager" \
	"gnome-control-center" \
	"gnome-initial-setup" \
	"gnome-remote-desktop" \
	"gnome-session-wayland-session" \
	"gnome-settings-daemon" \
	"${GNOME_SHELL_PKG:-gnome-shell}" \
	"gnome-user-docs" \
	"gvfs-fuse" \
	"gvfs-goa" \
	"gvfs-gphoto2" \
	"gvfs-mtp" \
	"gvfs-smb" \
	"libsane-hpaio" \
	"nautilus" \
	"orca" \
	"ptyxis" \
	"sane-backends-drivers-scanners" \
	"xdg-desktop-portal-gnome" \
	"xdg-user-dirs-gtk" \
	"yelp-tools"

dnf -y install \
	plymouth \
	plymouth-system-theme \
	fwupd \
	systemd-{resolved,container,oomd} \
	libcamera{,-{v4l2,gstreamer,tools}}

if [[ "${GNOME_VERSION:-50}" == "50" ]]; then
    dnf -y install gnome50-el10-compat libgda
else
    dnf -y install gnome49-el10-compat libgda
fi

# TEMPORARY: pin mutter to 49.4-4.el10 to stop the GNOME Shell boot crash.
#
# CentOS Stream 10's mutter-49.4-6.el10 backported a keymap patch (RHEL-106779)
# that changed the introspected Meta.Backend.set_keymap_async API. The c10s-gnome-49
# COPR enabled above still ships gnome-shell-49.5-100.el10gnomeqr built against the
# old API, and its "100" release outranks CS10's lockstep rebuild, so the stale shell
# sticks while mutter drifts to -6. gnome-shell then segfaults on login and GDM
# crash-loops to a black screen. Known-good pair: mutter-49.4-4 + gnome-shell-49.5-100
# (what the last working image, lts-hwe.20260519, shipped). -4 is still in the CS10
# AppStream repo, so a plain downgrade works.
#
# Only affects GNOME 49; GNOME 50 uses a different COPR. gnome-shell stays at 49.5-100.
# REMOVE THIS once c10s-gnome-49 ships a gnome-shell rebuilt against mutter >= 49.4-6
# (tracking: tuna-os/github-copr#27, fix in tuna-os/github-copr#28).
if [[ "${GNOME_VERSION:-50}" != "50" ]]; then
    # Bump together with GNOME_SHELL_GOOD (GNOME 49 COPR block above).
    MUTTER_GOOD="49.4-4.el${MAJOR_VERSION_NUMBER}"
    echo "--- pinning mutter to ${MUTTER_GOOD} (temporary GNOME Shell crash workaround) ---"
    if [[ "$(rpm -q --qf '%{VERSION}-%{RELEASE}' mutter)" != "${MUTTER_GOOD}" ]]; then
        dnf -y downgrade "mutter-${MUTTER_GOOD}" "mutter-common-${MUTTER_GOOD}"
    fi
    for n in mutter mutter-common; do
        v="$(rpm -q --qf '%{VERSION}-%{RELEASE}' "${n}")"
        [[ "${v}" == "${MUTTER_GOOD}" ]] || { echo "FATAL: ${n} is ${v}, expected ${MUTTER_GOOD}"; exit 1; }
    done
    dnf versionlock add mutter mutter-common
    echo "mutter pinned to ${MUTTER_GOOD} and versionlocked (TEMP)"
fi

# gnome-shell pin (GNOME 49 only; NOT part of the TEMPORARY mutter block above).
# Keep this when the mutter pin goes: it stops CS10 AppStream's gnome-shell
# (GnomeQR + libgirepository-1.0) from replacing the COPR build. Fail the build
# if anything swapped in another gnome-shell, and lock it now so the later dnf
# calls can't replace it. Drop it with GNOME_SHELL_GOOD (see the COPR block).
if [[ "${GNOME_VERSION:-50}" != "50" ]]; then
    v="$(rpm -q --qf '%{VERSION}-%{RELEASE}' gnome-shell)"
    [[ "${v}" == "${GNOME_SHELL_GOOD}" ]] || { echo "FATAL: gnome-shell is ${v}, expected COPR ${GNOME_SHELL_GOOD}"; exit 1; }
    dnf versionlock add gnome-shell
    echo "gnome-shell pinned to ${GNOME_SHELL_GOOD} and versionlocked"
fi

# This package adds "[systemd] Failed Units: *" to the bashrc startup
dnf -y remove console-login-helper-messages

# We need to remove centos-logos before applying bluefin's logos and after installing this package. Do not remove this!
rpm --erase --nodeps centos-logos
# HACK: There currently is no generic-logos equivalent like on Fedora
# We need this so packages like anaconda don't replace our logos by pulling in centos-logos again
dnf -y install https://kojipkgs.fedoraproject.org//packages/generic-logos/18.0.0/26.fc43/noarch/generic-logos-18.0.0-26.fc43.noarch.rpm
rpm --erase --nodeps --nodb generic-logos
