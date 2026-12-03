#!/usr/bin/env bash
set -euo pipefail
umask 022

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
project=$PWD
work=$(realpath -m -- "${WORK_DIR:-.build}")
output=$(realpath -m -- "${OUTPUT_DIR:-dist}")
inputs=$work/inputs
ubuntu_release=https://cdimages.ubuntu.com/ubuntu-base/releases/26.04.1/release
ubuntu_tar=ubuntu-base-26.04.1-base-arm64.tar.gz
ubuntu_sha=5a1906794ced63a71a8119c3f211ef5f0bbe0a243001b4bbd41fdf80c5b219fd
ubuntu_signer=843938DF228D22F7B3742BC0D94AA3F0EFE21092
ubuntu_archive=https://ports.ubuntu.com/ubuntu-ports

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

require() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null || die "Required tool missing: $tool"
    done
}

download() {
    local url=$1 file=$2 temporary
    [[ -f "$file" ]] && return 0
    temporary=$(mktemp -- "$file.XXXXXX")
    if ! curl --fail --silent --show-error --location --proto '=https' --retry 2 \
        --connect-timeout 15 --max-time 600 --output "$temporary" "$url"; then
        rm -f -- "$temporary"
        die "Download failed: $url"
    fi
    mv -f -- "$temporary" "$file"
}

check_hash() {
    local hash=$1 file=$2
    [[ -f "$file" ]] || die "Missing input: $file"
    printf '%s  %s\n' "$hash" "$file" | sha256sum --check --status ||
        die "SHA-256 mismatch: $file"
}

verify_base() {
    local status manifest_hash
    status=$(gpgv --status-fd 1 --keyring "$inputs/ubuntu-cdimage-keyring.gpg" \
        "$inputs/SHA256SUMS.gpg" "$inputs/SHA256SUMS") ||
        die "Ubuntu Base checksum signature verification failed"
    awk -v expected="$ubuntu_signer" '
        $2 == "VALIDSIG" && ($3 == expected || $NF == expected) { valid = 1 }
        END { exit !valid }
    ' <<<"$status" || die "Ubuntu Base signature used an unexpected key"
    manifest_hash=$(awk -v name="$ubuntu_tar" '$2 == "*" name || $2 == name {print $1}' \
        "$inputs/SHA256SUMS")
    [[ "$manifest_hash" == "$ubuntu_sha" ]] || die "Ubuntu Base signed digest differs from the pin"
    check_hash "$ubuntu_sha" "$inputs/$ubuntu_tar"
}

fetch() {
    local name commit digest url
    require curl gpgv sha256sum
    mkdir -p -- "$inputs"
    download https://archive.ubuntu.com/ubuntu/project/ubuntu-archive-keyring.gpg \
        "$inputs/ubuntu-cdimage-keyring.gpg"
    for name in SHA256SUMS SHA256SUMS.gpg "$ubuntu_tar"; do
        download "$ubuntu_release/$name" "$inputs/$name"
    done
    verify_base
    while read -r name commit digest; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        download "https://codeload.github.com/D-Robotics/$name/tar.gz/$commit" "$inputs/$name.tar.gz"
        check_hash "$digest" "$inputs/$name.tar.gz"
    done < config/sources.tsv
    while read -r name digest url; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        download "$url" "$inputs/$name"
        check_hash "$digest" "$inputs/$name"
    done < config/assets.tsv
}

extract_source() {
    local name=$1 destination=$2 digest
    digest=$(awk -v name="$name" '$1 == name {print $3}' config/sources.tsv)
    [[ "$digest" =~ ^[[:xdigit:]]{64}$ ]] || die "Source has no digest pin: $name"
    check_hash "$digest" "$inputs/$name.tar.gz"
    mkdir -p -- "$destination"
    tar --extract --gzip --no-same-owner --strip-components=1 \
        --file "$inputs/$name.tar.gz" --directory "$destination"
}

usage() {
    cat <<USAGE
Usage: $0 {fetch|kernel|image [--provision]|audit}

Run these stages inside the Ubuntu QEMU guest described in README.md.

  fetch   Download and verify pinned build inputs.
  kernel  Cross-compile the X5 kernel and profile assets as a regular user.
  image   Assemble a microSD candidate as root in the build VM.
          Use --provision to set an administrator password and enable SSH.
          The peripherals profile also prompts for Wi-Fi credentials.
  audit   Verify a candidate and optionally scan it with OVAL_FILE.

PROFILE defaults to base. Use PROFILE=peripherals for Wi-Fi, IMX219, and BPU.
USAGE
}

case "${1:-}" in
    -h|--help)
        usage
        ;;
    fetch)
        fetch
        ;;
    kernel)
        source scripts/kernel.sh
        build_kernel
        ;;
    image)
        [[ $# -eq 1 || ( $# -eq 2 && $2 == --provision ) ]] || die "Usage: $0 image [--provision]"
        if [[ ${RDKX5_PRIVATE_MOUNTS:-} != 1 ]]; then
            [[ $EUID -eq 0 ]] || die "Run image assembly as root inside the isolated build VM"
            require unshare
            export RDKX5_PRIVATE_MOUNTS=1
            exec unshare --mount --propagation private -- "$project/build.sh" "$@"
        fi
        source scripts/image.sh
        build_image "${2:-}"
        ;;
    audit)
        source scripts/audit.sh
        audit_image
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac
