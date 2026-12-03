# RDK X5 development board SD boot, modeled on x5-hobot-boot.
setenv board_dtb x5-rdk-v1p0
if test "${hb_board_id}" = "0x0301"; then
    setenv board_dtb x5-rdk
fi
setenv fdtfile "${board_dtb}.dtb"
if test -e ${devtype} ${devnum}:${devplist} ${prefix}enable-imx219-cam0; then
    setenv fdtfile "${board_dtb}-imx219-cam0.dtb"
fi
if ext4load ${devtype} ${devnum}:${devplist} ${fdt_addr_r} ${prefix}hobot/${fdtfile}; then
    if ext4load ${devtype} ${devnum}:${devplist} ${kernel_addr_r} ${prefix}Image; then
        setenv bootargs "console=tty1 console=ttyS0,115200 root=/dev/mmcblk${devnum}p${devplist} rootfstype=ext4 rw rootwait"
        booti ${kernel_addr_r} - ${fdt_addr_r}
    fi
fi
