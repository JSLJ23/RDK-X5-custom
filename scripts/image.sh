# Sourced by build.sh.
write_ubuntu_sources() {
    local destination=$1 uri=$2 expiry=$3
    local keyring=${4:-/usr/share/keyrings/ubuntu-archive-keyring.gpg}
    cat > "$destination" <<SOURCES
Types: deb
URIs: $uri
Suites: resolute resolute-updates resolute-security
Components: main restricted universe
Architectures: arm64
Signed-By: $keyring
Check-Valid-Until: $expiry
SOURCES
}

configure_rootfs() {
    local rootfs=$1 stage=$2 profile=$3 provision=$4
    local -a mounted=()
    trap 'for ((i=${#mounted[@]}-1; i>=0; --i)); do umount "${mounted[i]}"; done' EXIT
    mount --bind /dev "$rootfs/dev"
    mounted+=("$rootfs/dev")
    mount -t proc proc "$rootfs/proc"
    mounted+=("$rootfs/proc")
    rm -f -- "$rootfs/etc/resolv.conf" "$rootfs/etc/apt/sources.list"
    install -m 0644 /etc/resolv.conf "$rootfs/etc/resolv.conf"

    # Let package scripts enable services for boot while the rootfs is offline.
    printf '#!/bin/sh\nexit 101\n' > "$rootfs/usr/sbin/policy-rc.d"
    chmod 0755 "$rootfs/usr/sbin/policy-rc.d"
    # Use the build VM's package tools. dpkg runs target maintainer scripts
    # inside the ARM64 root using binfmt.
    local apt_state=$stage/apt
    chmod 0711 "$stage"
    install -d "$apt_state/lists/partial" "$apt_state/archives/partial" \
        "$apt_state/apt.conf.d" "$apt_state/sources.list.d"
    install -m 0644 "${BUILD_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}" "$apt_state/build-ca.crt"
    write_ubuntu_sources "$apt_state/build.sources" "https://snapshot.ubuntu.com/ubuntu/$snapshot" no \
        "$rootfs/usr/share/keyrings/ubuntu-archive-keyring.gpg"
    cat > "$apt_state/apt.conf" <<APT
Dir::Etc::parts "$apt_state/apt.conf.d";
Dir::Etc::main "/dev/null";
Dir::Etc::sourcelist "$apt_state/build.sources";
Dir::Etc::sourceparts "$apt_state/sources.list.d";
Dir::State::status "$rootfs/var/lib/dpkg/status";
Dir::State::lists "$apt_state/lists";
Dir::State::extended_states "$rootfs/var/lib/apt/extended_states";
Dir::Cache::archives "$apt_state/archives";
Dir::Cache::pkgcache "";
Dir::Cache::srcpkgcache "";
APT::Architecture "arm64";
#clear APT::Architectures;
APT::Architectures { "arm64"; };
Acquire::https::CaInfo "$apt_state/build-ca.crt";
Acquire::Languages "none";
DPkg::Use-Pty "0";
DPkg::Options { "--root=$rootfs"; "--force-architecture"; "--log=$rootfs/var/log/dpkg.log"; };
APT
    chroot "$rootfs" /usr/bin/true ||
        die "ARM64 translation unavailable. Enable qemu-aarch64 binfmt inside the build VM."
    export DEBIAN_FRONTEND=noninteractive
    local apt=(env APT_CONFIG="$apt_state/apt.conf" apt-get)
    "${apt[@]}" -o APT::Update::Error-Mode=any update
    "${apt[@]}" -y --no-install-recommends upgrade
    local packages=(
        ca-certificates systemd-sysv udev dbus dbus-user-session systemd-resolved \
        systemd-timesyncd sudo kmod iproute2 iputils-ping network-manager \
        wpasupplicant wireless-regdb v4l-utils e2fsprogs libstdc++6
    )
    if [[ -n "$provision" ]]; then
        packages+=(openssh-server)
    fi
    "${apt[@]}" -y --no-install-recommends install "${packages[@]}"
    chroot "$rootfs" passwd -l root
    if [[ "$profile" == peripherals ]]; then
        chroot "$rootfs" groupadd --system rdkx5-bpu
    fi
    local package_audit
    package_audit=$(chroot "$rootfs" dpkg --audit)
    [[ -z "$package_audit" ]] || die "Ubuntu package configuration is incomplete"
    dpkg-query --admindir="$rootfs/var/lib/dpkg" -W \
        -f='${binary:Package}\t${Version}\t${Architecture}\t${db:Status-Status}\n' |
        awk -F '\t' '$4 == "installed" {printf "%s\t%s\t%s\n",$1,$2,$3}' |
        LC_ALL=C sort > "$stage/ubuntu-packages.tsv"
    rm -f -- "$rootfs/usr/sbin/policy-rc.d" "$rootfs/etc/resolv.conf"
    ln -s /run/systemd/resolve/stub-resolv.conf "$rootfs/etc/resolv.conf"
    find "$rootfs/var/lib/apt/lists" -maxdepth 1 -type f -delete
    rm -f -- "$rootfs/var/lib/systemd/random-seed"
    truncate -s 0 "$rootfs/etc/machine-id"
    write_ubuntu_sources "$rootfs/etc/apt/sources.list.d/ubuntu.sources" \
        https://ports.ubuntu.com/ubuntu-ports yes

    printf '%s\n' rdkx5 > "$rootfs/etc/hostname"
    printf '%s\n' '127.0.0.1 localhost' '127.0.1.1 rdkx5' '::1 localhost ip6-localhost ip6-loopback' \
        > "$rootfs/etc/hosts"
    printf '%s\n' 'LABEL=rootfs / ext4 defaults 0 1' \
        'LABEL=CONFIG /boot/config vfat defaults,nodev,nosuid,noexec 0 2' > "$rootfs/etc/fstab"
    install -d -- "$rootfs/boot/config" "$rootfs/etc/systemd/resolved.conf.d"
    cat > "$rootfs/etc/systemd/resolved.conf.d/50-rdkx5.conf" <<'RESOLVED'
[Resolve]
LLMNR=no
MulticastDNS=no
RESOLVED
    systemctl --root="$rootfs" enable NetworkManager.service systemd-resolved.service \
        systemd-timesyncd.service serial-getty@ttyS0.service
    if [[ -n "$provision" ]]; then
        provision_rootfs "$rootfs" "$profile"
    else
        install -D -m 0755 scripts/first-login "$rootfs/usr/local/sbin/rdkx5-first-login"
        install -D -m 0644 config/rdkx5-first-login.service \
            "$rootfs/etc/systemd/system/rdkx5-first-login.service"
        systemctl --root="$rootfs" enable rdkx5-first-login.service
    fi
    systemctl --root="$rootfs" set-default multi-user.target
    umount "$rootfs/proc" "$rootfs/dev"
    trap - EXIT
}

provision_rootfs() (
    set +x
    local rootfs=$1 profile=$2 username password confirmation groups=sudo
    local LC_ALL=C
    IFS= read -r -p 'Administrator username [rdk]: ' username || die "Could not read username"
    username=${username:-rdk}
    [[ "$username" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "Invalid Linux username"
    IFS= read -rs -p "Password for $username: " password || die "Could not read password"
    printf '\n' >&2
    IFS= read -rs -p 'Confirm administrator password: ' confirmation || die "Could not read password"
    printf '\n' >&2
    [[ -n "$password" && "$password" == "$confirmation" ]] || die "Use a nonempty, matching password"
    if [[ "$profile" == peripherals ]]; then
        groups+=,rdkx5-bpu
    fi
    chroot "$rootfs" useradd --create-home --shell /bin/bash --groups "$groups" -- "$username"
    printf '%s:%s\n' "$username" "$password" | chroot "$rootfs" chpasswd
    unset password confirmation

    if [[ "$profile" == peripherals ]]; then
        (umask 077; python3 scripts/provision-wifi.py "$rootfs/etc/NetworkManager/system-connections")
    fi

    install -d -m 0755 "$rootfs/etc/ssh/sshd_config.d" "$rootfs/var/lib/rdkx5" \
        "$rootfs/etc/systemd/system/sshd-keygen.service.d"
    cat > "$rootfs/etc/ssh/sshd_config.d/10-rdkx5.conf" <<'SSH'
PasswordAuthentication yes
PermitRootLogin no
SSH
    # Let OpenSSH generate missing keys even if an earlier boot was interrupted.
    rm -f -- "$rootfs/etc/ssh"/ssh_host_*_key{,.pub}
    cat > "$rootfs/etc/systemd/system/sshd-keygen.service.d/10-rdkx5.conf" <<'KEYGEN'
[Unit]
ConditionFirstBoot=
KEYGEN
    systemctl --root="$rootfs" disable ssh.socket
    systemctl --root="$rootfs" enable ssh.service sshd-keygen.service
    printf '%s\n' "$username" > "$rootfs/var/lib/rdkx5/console-provisioned"
)

reuse_base_rootfs() {
    local rootfs=$1 stage=$2
    local base=$output/base
    local base_name=rdkx5-ubuntu-26.04.1-arm64-base.img
    local mountpoint=$stage/base-root
    [[ -r "$base/ubuntu-inputs.tsv" && -r "$base/$base_name" ]] || return 1
    [[ -r "$base/SHA256SUMS" && -r "$base/ubuntu-packages.tsv" ]] || return 1
    grep -Fqx "$(printf 'snapshot\t%s' "$snapshot")" "$base/ubuntu-inputs.tsv" || return 1
    local base_digest
    base_digest=$(awk -v name="$base_name" '$2 == name {print $1}' "$base/SHA256SUMS") || return 1
    check_hash "$base_digest" "$base/$base_name"
    mkdir -p "$mountpoint"
    if ! mount -t ext4 -o loop,ro,noload,offset=272629760 "$base/$base_name" "$mountpoint"; then
        printf '%s\n' "Rebuilding the signed userspace because the base image could not be mounted"
        return 1
    fi
    if [[ -e "$mountpoint/var/lib/rdkx5/console-provisioned" ]]; then
        umount "$mountpoint" || die "Could not unmount the base image"
        return 1
    fi
    rsync -aHAX --numeric-ids --exclude='/boot/' --exclude='/usr/lib/modules/' \
        -- "$mountpoint/" "$rootfs/" || die "Could not copy the verified base userspace"
    umount "$mountpoint" || die "Could not unmount the base image"
    install -d -- "$rootfs/boot/config" "$rootfs/lib/modules" ||
        die "Could not prepare boot and module directories"
    install -m 0644 -- "$base/ubuntu-packages.tsv" "$stage/ubuntu-packages.tsv" ||
        die "Could not copy the base package manifest"
}

pack_sd() {
    local rootfs=$1 image=$2 stage=$3
    local alignment=4194304 config_size=268435456 root_start root_size root_used
    root_start=$((alignment + config_size))
    root_used=$(du --apparent-size --summarize --block-size=1 "$rootfs" | cut -f1)
    root_size=$(((root_used * 12 / 10 + 536870912 + alignment - 1) / alignment * alignment))
    truncate -s "$config_size" "$stage/config.fat"
    mkfs.vfat -n CONFIG -F 32 -s 4 "$stage/config.fat"
    printf '# Reserved for RDK X5 board configuration.\n' > "$stage/README.TXT"
    mcopy -i "$stage/config.fat" "$stage/README.TXT" ::
    truncate -s "$root_size" "$stage/root.ext4"
    # Use the vendor restrictions plus compatibility with its older U-Boot ext4 reader.
    mkfs.ext4 -F -L rootfs -O '^huge_file,^64bit,^orphan_file,^metadata_csum_seed' \
        -d "$rootfs" "$stage/root.ext4"
    e2fsck -fn "$stage/root.ext4"

    truncate -s "$((root_start + root_size))" "$image"
    sfdisk --no-reread --no-tell-kernel "$image" <<PARTITIONS
label: dos
unit: sectors

start=$((alignment / 512)), size=$((config_size / 512)), type=c
start=$((root_start / 512)), size=$((root_size / 512)), type=83, bootable
PARTITIONS
    dd if="$stage/config.fat" of="$image" bs=4M seek=1 conv=notrunc,sparse status=none
    dd if="$stage/root.ext4" of="$image" bs=4M seek="$((root_start / alignment))" \
        conv=notrunc,sparse status=none
}

build_image() (
    [[ $EUID -eq 0 ]] || die "Run image assembly as root inside the isolated build VM"
    local provision=$1
    [[ -z "$provision" || -t 0 ]] || die "Run image --provision in an interactive terminal"
    require gpgv sha256sum chroot systemctl sfdisk mkfs.vfat mcopy mkfs.ext4 \
        e2fsck mkimage zstd rsync getcap python3 apt-get dpkg-query flock
    local profile=${PROFILE:-base}
    [[ "$profile" == base || "$profile" == peripherals ]] || die "Unknown profile: $profile"
    local kernel=$work/kernel/$profile/artifact
    [[ -r "$kernel/kernel.release" ]] || die "Build the $profile kernel first"
    verify_base
    (cd "$kernel" && sha256sum --check --quiet kernel.sha256)
    shopt -s nullglob
    local patches=(patches/*.patch)
    [[ $(<"$kernel/kernel.inputs") == "$(sha256sum config/sources.tsv "${patches[@]}")" ]] ||
        die "Kernel was built from a different source or patch set"
    mkdir -p -- "$output"
    exec 8>"$work/image.lock"
    flock -x 8
    local destination=$output/$profile publish=""
    [[ ! -e "$destination" ]] || die "Choose a fresh OUTPUT_DIR or move aside $destination"
    local rootfs stage name image artifacts patch_file
    stage=$(mktemp -d -- "$work/image.XXXXXX")
    trap 'rm -rf --one-file-system -- "$stage" "$publish"' EXIT
    rootfs=$stage/root
    artifacts=$stage/artifacts
    name=rdkx5-ubuntu-26.04.1-arm64-$profile
    image=$artifacts/$name.img
    mkdir -p -- "$rootfs" "$artifacts"
    if [[ "$profile" == peripherals && -z "$provision" ]] && reuse_base_rootfs "$rootfs" "$stage"; then
        chroot "$rootfs" groupadd --system rdkx5-bpu
    else
        tar --extract --gzip --same-owner --same-permissions --xattrs --acls \
            --file "$inputs/$ubuntu_tar" --directory "$rootfs"
        (configure_rootfs "$rootfs" "$stage" "$profile" "$provision")
    fi
    rsync -a --chown=root:root -- "$kernel/boot/" "$rootfs/boot/"
    install -d -- "$rootfs/lib/modules"
    rsync -a --chown=root:root -- "$kernel/lib/modules/" "$rootfs/lib/modules/"
    if [[ "$profile" == peripherals ]]; then
        install -D -m 0644 config/70-rdkx5-bpu.rules \
            "$rootfs/etc/udev/rules.d/70-rdkx5-bpu.rules"
        rsync -a --chown=root:root -- "$kernel/peripherals/" "$rootfs/"
        install -m 0644 config/assets.tsv "$artifacts/bpu-inputs.tsv"
    fi
    if [[ -n "$provision" ]]; then
        umask 077
    fi
    mkimage -A arm -T script -C none -n 'RDK X5 Ubuntu' \
        -d config/boot.cmd "$rootfs/boot/boot.scr"
    pack_sd "$rootfs" "$image" "$stage"
    zstd -T0 -5 --quiet -o "$image.zst" -- "$image"
    install -m 0644 -- "$stage/ubuntu-packages.tsv" "$artifacts/"
    install -m 0644 -- "$kernel"/{kernel.config,kernel.release,kernel.inputs,toolchain.txt} "$artifacts/"
    install -m 0644 -- config/sources.tsv "$artifacts/vendor-sources.tsv"
    for patch_file in "${patches[@]}"; do
        awk 'NR == 1 && $1 == "From" {print $2}' "$patch_file"
    done > "$artifacts/kernel-stable-commits.txt"
    printf '%s\t%s\n' "$ubuntu_tar" "$ubuntu_sha" snapshot "$snapshot" > "$artifacts/ubuntu-inputs.tsv"
    (cd "$artifacts" && sha256sum -- "$name.img" "$name.img.zst" > SHA256SUMS)

    RDK_IMAGE_PROFILE=$profile RDK_IMAGE_PROVISION=$provision \
        python3 scripts/inventory.py "$rootfs" "$artifacts"
    publish=$(mktemp -d -- "$output/.candidate.XXXXXX")
    if [[ -z "$provision" ]]; then
        chmod 0755 "$publish"
    fi
    rsync -rt --sparse -- "$artifacts/" "$publish/"
    if [[ ${SUDO_UID:-} =~ ^[0-9]+$ && ${SUDO_GID:-} =~ ^[0-9]+$ ]]; then
        chown -R -- "$SUDO_UID:$SUDO_GID" "$publish"
    fi
    mv -T -- "$publish" "$destination"
    printf 'Build candidate available at %s\n' "$destination"
)
