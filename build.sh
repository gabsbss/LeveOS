#!/bin/bash
# Gera levebook.iso (Ubuntu 24.04 + LXQt + zram, UEFI com Secure Boot). Rodar como root no Ubuntu 24.04.
set -euo pipefail
OUT=$(pwd)/levebook.iso
W=$(mktemp -d /var/tmp/levebook.XXXXXX)
R=$W/root; I=$W/iso
M=http://archive.ubuntu.com/ubuntu
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y debootstrap squashfs-tools xorriso mtools dosfstools
debootstrap --variant=minbase noble "$R" $M
cat > "$R/etc/apt/sources.list" <<L
deb $M noble main restricted universe multiverse
deb $M noble-updates main restricted universe multiverse
deb http://security.ubuntu.com/ubuntu noble-security main restricted universe multiverse
L
printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod +x "$R/usr/sbin/policy-rc.d"
mount -t proc proc "$R/proc"; mount -t sysfs sys "$R/sys"; mount --bind /dev "$R/dev"; mount -t devpts pts "$R/dev/pts"
cleanup(){ for p in dev/pts dev sys proc; do mountpoint -q "$R/$p" && umount -l "$R/$p"; done; }
trap cleanup EXIT
chroot "$R" apt-get update
chroot "$R" apt-get -y dist-upgrade
chroot "$R" apt-get install -y --no-install-recommends \
  linux-image-generic linux-firmware firmware-sof-signed intel-microcode wireless-regdb \
  casper initramfs-tools systemd-sysv sudo dbus-user-session locales \
  xserver-xorg xserver-xorg-input-libinput xinit sddm lxqt-core lxqt-config lxqt-policykit openbox breeze-icon-theme \
  network-manager network-manager-gnome pipewire-audio pavucontrol-qt \
  falkon qterminal pcmanfm-qt featherpad systemd-zram-generator gparted fonts-dejavu-core \
  wpasupplicant iw rfkill alsa-ucm-conf alsa-topology-conf rtkit upower lxqt-powermanagement \
  pciutils usbutils xdg-utils gvfs-backends alsa-utils
# deixa o NetworkManager cuidar tambem de rede cabeada e ancoragem USB
: > "$R/etc/NetworkManager/conf.d/10-globally-managed-devices.conf"
# sem systemd-resolved, o NetworkManager precisa escrever o /etc/resolv.conf (DNS)
printf '[main]\ndns=default\nrc-manager=file\n' > "$R/etc/NetworkManager/conf.d/20-levebook-dns.conf"
# confere o que --no-install-recommends ja deixou de fora uma vez
for b in usr/sbin/wpa_supplicant usr/share/alsa/ucm2; do [ -e "$R/$b" ] || { echo "ERRO: faltou $b"; exit 1; }; done
printf '[zram0]\nzram-size = ram * 3 / 4\ncompression-algorithm = zstd\n' > "$R/etc/systemd/zram-generator.conf"
echo 'vm.swappiness=100' > "$R/etc/sysctl.d/99-levebook.conf"
echo 'pt_BR.UTF-8 UTF-8' > "$R/etc/locale.gen"; chroot "$R" locale-gen
echo 'LANG=pt_BR.UTF-8' > "$R/etc/default/locale"
printf 'XKBMODEL="abnt2"\nXKBLAYOUT="br"\n' > "$R/etc/default/keyboard"
ln -sf /usr/share/zoneinfo/America/Sao_Paulo "$R/etc/localtime"
cat > "$R/etc/casper.conf" <<L
export USERNAME="live"
export USERFULLNAME="Live"
export HOST="levebook"
export BUILD_SYSTEM="Ubuntu"
export FLAVOUR="levebook"
L
mkdir -p "$R/etc/sddm.conf.d"
printf '[Autologin]\nUser=live\nSession=lxqt.desktop\n' > "$R/etc/sddm.conf.d/autologin.conf"
# tira firmware de hardware que este notebook nao usa
for d in amdgpu radeon nvidia netronome mellanox liquidio qed qcom mrvl ti-connectivity cxgb4 bnx2x dpaa2; do rm -rf "${R:?}/usr/lib/firmware/$d"; done
# o casper grava uma sessao vazia no sddm; este script corrige depois dele
cat > "$R/usr/share/initramfs-tools/scripts/casper-bottom/16levebook" <<'L'
#!/bin/sh
[ "$1" = prereqs ] && { echo 15autologin; exit 0; }
printf '[Autologin]\nUser=live\nSession=lxqt.desktop\n' > /root/etc/sddm.conf
L
chmod +x "$R/usr/share/initramfs-tools/scripts/casper-bottom/16levebook"
chroot "$R" update-initramfs -u
# assinados para Secure Boot
chroot "$R" apt-get install -y --no-install-recommends shim-signed grub-efi-amd64-signed
mkdir -p "$I/casper" "$I/boot/grub" "$I/EFI/BOOT" "$I/.disk"
cp "$R"/boot/vmlinuz-* "$I/casper/vmlinuz"
cp "$R"/boot/initrd.img-* "$I/casper/initrd"
cp "$R/usr/lib/shim/shimx64.efi.signed.latest" "$I/EFI/BOOT/BOOTX64.EFI"
cp "$R/usr/lib/shim/mmx64.efi" "$I/EFI/BOOT/mmx64.efi"
cp "$R/usr/lib/grub/x86_64-efi-signed/gcdx64.efi.signed" "$I/EFI/BOOT/grubx64.efi"
echo "LeveBook 0.1" > "$I/.disk/info"
cat > "$I/boot/grub/grub.cfg" <<L
set timeout=5
search --no-floppy --set=root --file /.disk/info
menuentry "LeveBook (Live)" {
  linux /casper/vmlinuz boot=casper quiet locale=pt_BR.UTF-8 keyboard-configuration/layoutcode=br ---
  initrd /casper/initrd
}
menuentry "LeveBook (modo grafico seguro)" {
  linux /casper/vmlinuz boot=casper nomodeset locale=pt_BR.UTF-8 keyboard-configuration/layoutcode=br ---
  initrd /casper/initrd
}
L
chroot "$R" apt-get clean
rm -f "$R/usr/sbin/policy-rc.d" "$R/etc/resolv.conf"
cleanup; trap - EXIT
mksquashfs "$R" "$I/casper/filesystem.squashfs" -comp zstd -b 1M -noappend -no-progress
truncate -s 16M "$W/efi.img"; mkfs.vfat "$W/efi.img" >/dev/null
mcopy -s -i "$W/efi.img" "$I/EFI" ::
xorriso -as mkisofs -r -J -V LEVEBOOK -o "$OUT" \
  -append_partition 2 0xef "$W/efi.img" -appended_part_as_gpt \
  -eltorito-alt-boot -e --interval:appended_partition_2:all:: -no-emul-boot "$I"
ls -lh "$OUT"
