#!/bin/bash

set -xeuo pipefail

sed -i 's|uupd|& --disable-module-distrobox|' /usr/lib/systemd/system/uupd.service

# Enable sleep then hibernation by DEFAULT!
sed -i 's/#HandleLidSwitch=.*/HandleLidSwitch=suspend-then-hibernate/g' /usr/lib/systemd/logind.conf
sed -i 's/#HandleLidSwitchDocked=.*/HandleLidSwitchDocked=suspend-then-hibernate/g' /usr/lib/systemd/logind.conf
sed -i 's/#HandleLidSwitchExternalPower=.*/HandleLidSwitchExternalPower=suspend-then-hibernate/g' /usr/lib/systemd/logind.conf
sed -i 's/#SleepOperation=.*/SleepOperation=suspend-then-hibernate/g' /usr/lib/systemd/logind.conf
systemctl enable brew-setup.service
systemctl enable gdm.service
systemctl enable firewalld.service
systemctl enable fwupd.service
systemctl --global enable podman-auto-update.timer
systemctl disable rpm-ostree.service
systemctl enable dconf-update.service
# systemctl --global enable bazaar.service
systemctl disable mcelog.service
systemctl enable tailscaled.service
systemctl enable uupd.timer
# Copies the FlatPark filter into /var/lib/flatpak/repo so sandboxed Bazaar can
# read it. A preset is not applied to existing installs, so enable it here too.
systemctl enable flatpark-filter-copy.path
test "$(systemctl is-enabled flatpark-filter-copy.path)" = enabled
# Syncs the FlatPark remote metadata as root after boot, so Bazaar does not
# have to (its sandboxed UpdateRemote call fails). Same preset caveat.
systemctl enable flatpark-metadata-sync.timer
test "$(systemctl is-enabled flatpark-metadata-sync.timer)" = enabled
test -f /usr/lib/systemd/system/flatpark-metadata-sync.service
flatpak remote-modify --help | grep -- '--update-metadata' >/dev/null
systemctl enable ublue-system-setup.service
systemctl --global enable ublue-user-setup.service
systemctl --global enable ublue-gtk3-theme-sync.service
# ChairLift: build.sh copies it on non-DX images only (not dx, not gdx).
# Fail the build if a non-DX image misses any of the image half of the
# projectbluefin/tap chairlift cask, or a DX image has any of it.
CHAIRLIFT_FILES=(
    /usr/bin/chairlift-helper
    /usr/bin/brew-preinstall
    /usr/libexec/brew-preinstall
    /usr/libexec/bootc-update-stage
    /usr/lib/systemd/user/brew-preinstall.service
    /usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.livery.gschema.xml
    /usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.updates.gschema.xml
    /usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.firstrun.gschema.xml
    /usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.printers.gschema.xml
    /usr/share/polkit-1/actions/io.projectbluefin.chairlift.ublue.policy
    /usr/share/polkit-1/actions/io.projectbluefin.chairlift.bootc.policy
    /usr/share/applications/io.projectbluefin.chairlift.desktop
    /usr/share/ublue-os/homebrew/preinstall.d/chairlift.Brewfile
    /usr/share/chairlift/config.yml
    /usr/share/chairlift/channels.yml
)
if [ "${ENABLE_DX:-0}" != "1" ] && [ "${ENABLE_GDX:-0}" != "1" ]; then
    # Installs the OS-managed Homebrew packages (ChairLift) at login. A user
    # preset is not applied to existing users, so enable it globally.
    systemctl --global enable brew-preinstall.service
    # The ChairLift icons come from the image; refresh the hicolor cache so
    # users without the cask's ~/.local copy (everyone but UID 1000) see them.
    gtk-update-icon-cache -f -t /usr/share/icons/hicolor
    for i in "${CHAIRLIFT_FILES[@]}"; do
        test -f "$i"
    done
    test -x /usr/bin/chairlift-helper
    test -x /usr/libexec/brew-preinstall
    grep -qx 'cask "projectbluefin/tap/chairlift"' /usr/share/ublue-os/homebrew/preinstall.d/chairlift.Brewfile
    test "$(systemctl --global is-enabled brew-preinstall.service)" = enabled
    grep -aq io.projectbluefin.chairlift /usr/share/icons/hicolor/icon-theme.cache
else
    for i in "${CHAIRLIFT_FILES[@]}"; do
        test ! -e "$i"
    done
    test ! -e /usr/share/ublue-os/homebrew/preinstall.d
    if systemctl --global is-enabled brew-preinstall.service; then
        echo "brew-preinstall.service is enabled on a DX image"
        exit 1
    fi
fi
# Compass is no longer shipped on any image. brew-preinstall removes the
# formula from existing installs once its Brewfile is gone.
COMPASS_FILES=(
    /usr/lib/systemd/user/compass.service
    /usr/lib/systemd/user-preset/01-compass.preset
    /usr/share/ublue-os/homebrew/preinstall.d/compass.Brewfile
)
for i in "${COMPASS_FILES[@]}"; do
    test ! -e "$i"
done
if systemctl --global is-enabled compass.service; then
    echo "compass.service is enabled"
    exit 1
fi
compass_wants=$(find /etc/systemd/user /usr/lib/systemd/user -path '*.wants/*' -name compass.service)
if [[ -n "${compass_wants}" ]]; then
    echo "compass.service is wanted by a user target: ${compass_wants}"
    exit 1
fi
if [[ -d /usr/share/ublue-os/homebrew/preinstall.d ]] &&
    grep -rliE 'compass|experimental-tap' /usr/share/ublue-os/homebrew/preinstall.d; then
    echo "A preinstall.d Brewfile installs Compass or uses the experimental tap"
    exit 1
fi
if grep -rli compass /etc/dconf/db/distro.d; then
    echo "A dconf default in distro.d binds Compass"
    exit 1
fi
# Assigned first so a gsettings failure fails the build under set -e.
enabled_extensions=$(gsettings get org.gnome.shell enabled-extensions)
if [[ "${enabled_extensions}" == *compass* ]]; then
    echo "Compass is in the default enabled-extensions"
    exit 1
fi
custom_keybindings=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
if [[ "${custom_keybindings}" == *compass* ]]; then
    echo "Compass is in the default custom-keybindings"
    exit 1
fi
# luks-tpm2-autounlock (ujust toggle-tpm2) must bind the TPM2 enrollment to
# PCR 7. An empty PCR set lets any OS booted on the machine unseal the key.
grep -qF -- '--tpm2-pcrs=7 ' /usr/bin/luks-tpm2-autounlock
if grep -qF -- "--tpm2-pcrs=''" /usr/bin/luks-tpm2-autounlock; then
    echo "luks-tpm2-autounlock enrolls the TPM2 key with no PCRs"
    exit 1
fi
systemctl mask bootc-fetch-apply-updates.timer bootc-fetch-apply-updates.service
systemctl disable sshd.service

# Disable lastlog display on previous failed login in GDM (This makes logins slow)
authselect enable-feature with-silent-lastlog

# Enable polkit rules for fingerprint sensors via fprintd
authselect enable-feature with-fingerprint

sed -i -e "s@PrivateTmp=.*@PrivateTmp=no@g" /usr/lib/systemd/system/systemd-resolved.service
# FIXME: this does not yet work, the resolution service fails for somer reason
# enable systemd-resolved for proper name resolution
systemctl enable systemd-resolved.service
