# Sourced by build.sh.
build_kernel() (
    [[ $EUID -ne 0 ]] || die "Build vendor kernel source as an unprivileged user"
    local profile=${PROFILE:-base}
    [[ "$profile" == base || "$profile" == peripherals ]] || die "Unknown profile: $profile"
    local cross=${CROSS_COMPILE:-aarch64-linux-gnu-}
    local compiler=${KERNEL_CC:-${cross}gcc-16}
    require make patch tar bison flex bc depmod flock "${cross}ld" "$compiler"
    local kernel_dir=$work/kernel/$profile
    local build_dir=$kernel_dir/objects artifact=$kernel_dir/artifact
    local source_lock source_id source_dir source_stamp
    local stage="" candidate="" patch_file
    shopt -s nullglob
    local patches=(patches/*.patch)
    source_lock=$(sha256sum config/sources.tsv "${patches[@]}")
    source_id=$(printf '%s\n' "$source_lock" | sha256sum)
    source_dir=$work/kernel-source-${source_id%% *}
    source_stamp=$source_dir/.rdkx5-inputs
    mkdir -p -- "$work" "$build_dir"
    exec 9>"$work/kernel.lock"
    flock -x 9
    trap 'rm -rf -- "$stage" "$candidate"' EXIT

    if [[ ! -f "$source_stamp" ]]; then
        [[ ! -e "$source_dir" ]] || die "Remove incomplete kernel-source directory before retrying"
        stage=$(mktemp -d -- "$work/source.XXXXXX")
        extract_source x5-kernel "$stage/linux"
        extract_source x5-drv-camsys "$stage/linux/drivers/media/platform/horizon/camsys"
        if [[ "$profile" == peripherals ]]; then
            extract_source x5-hobot-drivers "$stage/hobot-drivers"
        fi
        # Normalize the vendor's CRLF headers before applying the Realtek patch.
        local realtek_phy=$stage/linux/drivers/staging/rtl8852bs/phl/hal_g6/phy
        sed -i 's/\r$//' "$realtek_phy/bb/halbb_physts.h" \
            "$realtek_phy/rf/halrf_8852b/halrf_ops_rtl8852b.h"
        for patch_file in "${patches[@]}"; do
            patch --directory "$stage/linux" --batch --forward --fuzz=0 --no-backup-if-mismatch -p1 < "$patch_file"
        done
        printf '%s\n' "$source_lock" > "$stage/.rdkx5-inputs"
        mv -- "$stage" "$source_dir"
    fi
    [[ $(<"$source_stamp") == "$source_lock" ]] ||
        die "Kernel sources or patches changed. Use a fresh WORK_DIR."
    if [[ "$profile" == peripherals && ! -d "$source_dir/hobot-drivers" ]]; then
        extract_source x5-hobot-drivers "$source_dir/hobot-drivers"
    fi

    local kbuild=(make -C "$source_dir/linux" O="$build_dir"
        ARCH=arm64 CROSS_COMPILE="$cross" CC="$compiler" DTC_FLAGS=-@)
    export KBUILD_BUILD_USER=rdkx5 KBUILD_BUILD_HOST=builder
    export KBUILD_BUILD_TIMESTAMP="2026-12-02 00:00:00 UTC"
    "${kbuild[@]}" hobot_x5_rdk_ubuntu_defconfig
    "$source_dir/linux/scripts/config" --file "$build_dir/.config" \
        --set-str LOCALVERSION "-rdkx5-$profile" \
        --disable LOCALVERSION_AUTO --disable FW_LOADER_USER_HELPER_FALLBACK \
        --enable EXT4_FS --enable DEVTMPFS --enable DEVTMPFS_MOUNT \
        --enable CGROUPS --enable SECCOMP --enable SECCOMP_FILTER \
        --enable MEMFD_CREATE --disable CRYPTO_USER_API_AEAD \
        --disable INET_ESP --disable IPV6_ESP --disable AF_RXRPC \
        --disable DEBUG_INFO \
        --enable DEBUG_INFO_NONE
    if [[ "$profile" == base ]]; then
        "$source_dir/linux/scripts/config" --file "$build_dir/.config" \
            --disable AIC8800_WLAN_SUPPORT --disable BRCMFMAC \
            --disable RTL8723BS --disable RTL8723DU --disable RTL8852BS \
            --disable HOBOT_VIO --disable HOBOT_VIO_N2D --disable HOBOT_CAMSYS \
            --disable DRM_VERISILICON --disable PHY_SNPS_MIPI_DPHY
    fi
    "${kbuild[@]}" olddefconfig
    local needed
    for needed in EXT4_FS DEVTMPFS DEVTMPFS_MOUNT CGROUPS SECCOMP_FILTER MMC_BLOCK; do
        grep -qx "CONFIG_${needed}=y" "$build_dir/.config" ||
            die "Kernel config is missing CONFIG_${needed}=y"
    done
    "${kbuild[@]}" -j"${JOBS:-$(nproc)}" Image dtbs modules

    local release dtb
    candidate=$(mktemp -d -- "$kernel_dir/artifact.XXXXXX")
    release=$("${kbuild[@]}" -s kernelrelease)
    mkdir -p -- "$candidate/boot/hobot"
    install -m 0644 -- "$build_dir/arch/arm64/boot/Image" "$candidate/boot/Image"
    for dtb in x5-rdk.dtb x5-rdk-v1p0.dtb; do
        install -m 0644 -- "$build_dir/arch/arm64/boot/dts/hobot/$dtb" "$candidate/boot/hobot/$dtb"
    done
    "${kbuild[@]}" INSTALL_MOD_PATH="$candidate" INSTALL_MOD_STRIP=1 modules_install
    if [[ "$profile" == peripherals ]]; then
        local bpu=$source_dir/hobot-drivers/bpu-hw_io
        "${kbuild[@]}" M="$bpu" modules
        "${kbuild[@]}" M="$bpu" INSTALL_MOD_PATH="$candidate" INSTALL_MOD_STRIP=1 modules_install
        source scripts/peripherals.sh
        prepare_peripherals "$candidate" "$compiler"
    fi
    rm -f -- "$candidate/lib/modules/$release/build" "$candidate/lib/modules/$release/source"
    depmod -b "$candidate" "$release"
    install -m 0644 -- "$build_dir/.config" "$candidate/kernel.config"
    printf '%s\n' "$release" > "$candidate/kernel.release"
    printf '%s\n' "$source_lock" > "$candidate/kernel.inputs"
    sha256sum scripts/kernel.sh scripts/peripherals.sh >> "$candidate/kernel.inputs"
    "$compiler" --version > "$candidate/toolchain.txt"
    "${cross}ld" --version >> "$candidate/toolchain.txt"
    (cd "$candidate" && find boot lib -type f -print0 | sort -z | xargs -0 sha256sum > kernel.sha256)
    if [[ "$profile" == peripherals ]]; then
        (cd "$candidate" && find peripherals -type f -print0 | sort -z | xargs -0 sha256sum >> kernel.sha256)
    fi
    rm -rf -- "$artifact"
    mv -- "$candidate" "$artifact"
    printf 'Built %s in %s\n' "$release" "$artifact"
)
