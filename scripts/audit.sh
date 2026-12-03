# Sourced by build.sh.
audit_image() (
    require gpgv python3 sha256sum zstd sfdisk mdir e2fsck debugfs dumpimage
    local profile=${PROFILE:-base}
    [[ "$profile" == base || "$profile" == peripherals ]] || die "Unknown profile: $profile"
    local candidate=$output/$profile
    local image=$candidate/rdkx5-ubuntu-26.04.1-arm64-$profile.img
    [[ -r "$image" ]] || die "Missing candidate image: $image"
    verify_base
    (cd "$candidate" && sha256sum --check --strict SHA256SUMS)
    zstd --test --quiet -- "$image.zst"
    local stage
    stage=$(mktemp -d -- "$work/audit.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    sfdisk --json "$image" > "$stage/layout.json"
    python3 - "$stage/layout.json" "$image" <<'PY'
import json
import os
import sys

with open(sys.argv[1]) as stream:
    table = json.load(stream)["partitiontable"]
parts = table["partitions"]
if not (
    table["label"] == "dos"
    and table["sectorsize"] == 512
    and len(parts) == 2
    and parts[0]["start"] == 8192
    and parts[0]["size"] == 524288
    and parts[0]["type"].lower() == "c"
    and parts[1]["start"] == 532480
    and parts[1]["type"] == "83"
    and parts[1].get("bootable")
    and (parts[1]["start"] + parts[1]["size"]) * 512 == os.path.getsize(sys.argv[2])
):
    raise SystemExit("Image does not match the X5 microSD layout")
PY
    mdir -i "$image@@4194304" :: > "$stage/fat-list.txt"
    dd if="$image" of="$stage/root.ext4" bs=4M skip=65 conv=sparse status=none
    e2fsck -fn "$stage/root.ext4" > "$stage/ext4-check.txt"
    debugfs -R 'cat /usr/lib/os-release' "$stage/root.ext4" > "$stage/os-release"
    grep -qx 'VERSION_ID="26.04"' "$stage/os-release" || die "Expected Ubuntu 26.04 in image"
    grep -qx 'ID=ubuntu' "$stage/os-release" || die "Expected Ubuntu in image"
    local release
    release=$(<"$candidate/kernel.release")
    local files=(/boot/Image /boot/boot.scr /boot/hobot/x5-rdk.dtb /boot/hobot/x5-rdk-v1p0.dtb)
    if [[ "$profile" == peripherals ]]; then
        require modinfo
        files+=(/boot/hobot/x5-rdk-imx219-cam0.dtb /boot/hobot/x5-rdk-v1p0-imx219-cam0.dtb
            "/usr/lib/modules/$release/extra/bpu_hw_io_x5.ko" /usr/lib/rdkx5/model.bin
            /usr/lib/rdkx5/fixture.nv12 /usr/lib/rdkx5/bpu-smoke)
    fi
    local file
    (
        cd -- "$stage"
        for file in "${files[@]}"; do
            debugfs -R "dump $file ${file##*/}" root.ext4
            [[ -s "${file##*/}" ]] || die "Missing file in image: $file"
        done
    )
    dumpimage -l "$stage/boot.scr" > "$stage/boot-image.txt"
    grep -q 'Script' "$stage/boot-image.txt" || die "Invalid U-Boot script image"
    if [[ "$profile" == peripherals ]]; then
        [[ $(modinfo -F vermagic "$stage/bpu_hw_io_x5.ko") == "$release "* ]] ||
            die "BPU module does not match the image kernel"
        local model_hash
        model_hash=$(awk '$1 == "mobilenetv4_conv_small_bayese_224x224_nv12.bin" {print $2}' config/assets.tsv)
        check_hash "$model_hash" "$stage/model.bin"
        [[ $(wc -c < "$stage/fixture.nv12") -eq 75264 ]] || die "Invalid BPU input frame size"
    fi
    debugfs -R "stat /lib/modules/$release/modules.dep" "$stage/root.ext4" > "$stage/modules.txt"
    grep -q '^Inode:' "$stage/modules.txt" || die "Kernel module index is missing"
    local kernel=$work/kernel/$profile/artifact
    if [[ -r "$kernel/kernel.sha256" ]]; then
        for file in Image hobot/x5-rdk.dtb hobot/x5-rdk-v1p0.dtb; do
            cmp -- "$stage/${file##*/}" "$kernel/boot/$file"
        done
    fi
    install -m 0644 "$stage/layout.json" "$stage/boot-image.txt" "$stage/ext4-check.txt" "$candidate/"

    if [[ -n "${OVAL_FILE:-}" ]]; then
        [[ -r "$OVAL_FILE" ]] || die "Could not read the Ubuntu OVAL file"
        require oscap
        mkdir -p "$stage/root/etc" "$stage/root/usr/lib" "$stage/root/var/lib/dpkg"
        (
            cd -- "$stage"
            debugfs -R 'dump /usr/lib/os-release root/usr/lib/os-release' root.ext4
            ln -s ../usr/lib/os-release root/etc/os-release
            debugfs -R 'dump /etc/lsb-release root/etc/lsb-release' root.ext4
            debugfs -R 'dump /var/lib/dpkg/status root/var/lib/dpkg/status' root.ext4
        )
        OSCAP_PROBE_ROOT="$stage/root" oscap oval eval --without-syschar \
            --results "$stage/ubuntu-oval.xml" --report "$stage/ubuntu-oval.html" "$OVAL_FILE" \
            > "$stage/ubuntu-oval.log" 2>&1 || {
            cat "$stage/ubuntu-oval.log" >&2
            die "OpenSCAP could not complete the package scan"
        }
        grep -qx 'Definition oval:com.ubuntu.resolute:def:100: true' "$stage/ubuntu-oval.log" ||
            die "OpenSCAP did not identify the image as Ubuntu Resolute"
        python3 scripts/oval-summary.py "$OVAL_FILE" "$stage/ubuntu-oval.xml" \
            > "$stage/ubuntu-oval-findings.tsv"
        install -m 0644 "$stage"/ubuntu-oval.{xml,html,log} "$stage/ubuntu-oval-findings.tsv" "$candidate/"
        sha256sum -- "$OVAL_FILE" > "$candidate/ubuntu-oval-input.sha256"
    fi

    local oval_status=pending high_priority
    if [[ -f "$candidate/ubuntu-oval-findings.tsv" ]]; then
        high_priority=$(awk -F '\t' '$2 == "critical" || $2 == "high" {count++} END {print count+0}' \
            "$candidate/ubuntu-oval-findings.tsv")
        oval_status="complete, with $high_priority high or critical positive Ubuntu package checks"
    fi
    cat > "$candidate/audit.md" <<REPORT
# RDK X5 $profile image audit

Kernel release \`$release\`. Status **candidate**.

## Host checks

- Verified the Ubuntu Base signature and digest and the raw and compressed image checksums.
- Checked the partition layout, ext4 filesystem, U-Boot script, device trees,
  Ubuntu version, and kernel module index.
- The Ubuntu package scan is $oval_status. Scan results are recorded in
  \`ubuntu-oval-findings.tsv\` when OVAL data is supplied.
- The package and executable inventories are in \`sbom.cdx.json\` and
  \`image-inventory.json\`.

## Pending review

Verify physical boot, peripherals, and network activity. Review the X5 kernel
against upstream security fixes and assess opaque vendor software, including
the existing NAND boot firmware.
REPORT
    printf 'Candidate audit written to %s/audit.md\n' "$candidate"
)
