# Sourced during the unprivileged build of the peripherals profile.
prepare_peripherals() (
    local candidate=$1 compiler=$2
    require dtc fdtoverlay python3
    local stage assets=$candidate/peripherals runtime name digest
    stage=$(mktemp -d -- "$work/peripherals.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    for name in x5-hobot-dtb x5-hobot-wifi x5-hobot-dnn x5-hobot-multimedia; do
        extract_source "$name" "$stage/$name"
    done

    local overlay=$stage/imx219.dtbo board
    dtc -q -@ -I dts -O dtb -o "$overlay" \
        "$stage/x5-hobot-dtb/debian/boot/overlays/dtoverlay_cam0_imx219.dts"
    for board in x5-rdk x5-rdk-v1p0; do
        fdtoverlay -i "$candidate/boot/hobot/$board.dtb" -o \
            "$candidate/boot/hobot/$board-imx219-cam0.dtb" "$overlay"
    done

    local firmware=$stage/x5-hobot-wifi/debian
    install -d "$assets/vendor/etc/firmware" "$assets/usr/lib/firmware/brcm"
    # Only radio files used by the SDIO driver. Omit the vendor Bluetooth programs.
    install -m 0644 "$firmware"/vendor/etc/firmware/{aic_*.txt,fw_*.bin,fmacfw_*.bin} \
        "$assets/vendor/etc/firmware/"
    install -m 0644 "$firmware"/lib/firmware/brcm/brcmfmac43430-sdio.{bin,txt} \
        "$assets/usr/lib/firmware/brcm/"

    runtime=$assets/usr/lib/rdkx5
    local dnn=$stage/x5-hobot-dnn/x5/usr
    local multimedia=$stage/x5-hobot-multimedia/debian/usr/hobot/lib
    install -d "$runtime"
    install -m 0644 "$dnn"/lib/{libdnn.so,libhbrt_bayes_aarch64.so} "$runtime/"
    for name in libcnn_intf.so.1 libhbmem.so.1 libalog.so.1; do
        install -m 0644 "$multimedia/$name" "$runtime/$name"
    done
    local compiler_args=()
    if [[ -n "${BPU_SYSROOT:-}" ]]; then
        compiler_args+=("--sysroot=$BPU_SYSROOT")
    fi
    "$compiler" "${compiler_args[@]}" -std=c11 -O2 -Wall -Wextra -Werror \
        -I"$dnn/include/dnn" scripts/bpu-smoke.c -o "$runtime/bpu-smoke" \
        -L"$runtime" -Wl,-rpath-link,"$runtime" -ldnn
    while read -r name digest _; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        check_hash "$digest" "$inputs/$name"
    done < config/assets.tsv
    install -m 0644 "$inputs"/mobilenetv4_conv_small_bayese_224x224_nv12.bin "$runtime/model.bin"
    python3 scripts/prepare_nv12.py "$inputs/great_grey_owl.JPEG" "$runtime/fixture.nv12"
    install -D -m 0755 scripts/bpu-smoke "$assets/usr/local/bin/rdkx5-bpu-smoke"
    install -d "$assets/etc/modules-load.d"
    printf '%s\n' bpu_hw_io_x5 > "$assets/etc/modules-load.d/rdkx5-bpu.conf"
)
