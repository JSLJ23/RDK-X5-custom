# Ubuntu 26.04 for RDK X5

Build headless ARM64 microSD images for the D-Robotics RDK X5 development
board. The images combine Ubuntu Base 26.04.1 with a pinned X5 Linux 6.1.83
kernel and upstream security backports. The board uses its existing NAND boot
firmware.

## Profiles

| Profile | Network |
| --- | --- |
| `base` | Ethernet |
| `peripherals` | Wi-Fi and Ethernet |

Both profiles include USB. The peripheral profile adds opt-in IMX219 support on
CAM0 and a BPU smoke test. Both profiles are candidates pending
[on-board validation and security review](SECURITY.md).

## Build a headless image

Use `--provision` to set up the administrator and enable SSH in the image.
With the peripheral profile, you can also save Wi-Fi credentials before
flashing. First-boot login is over SSH.

Use a disposable Ubuntu build VM with at least 20 GB of free space. The
following packages cover cross-compiling and image assembly on Ubuntu 26.04
x86-64. ARM64 package scripts run through QEMU binfmt in that VM.

```bash
sudo apt-get update
sudo apt-get install build-essential gcc-11-aarch64-linux-gnu \
  binutils-aarch64-linux-gnu libc6-dev-arm64-cross libstdc++6-arm64-cross \
  bison flex bc libelf-dev libssl-dev curl gpgv kmod qemu-user-binfmt \
  u-boot-tools dosfstools mtools e2fsprogs fdisk util-linux rsync zstd \
  libcap2-bin device-tree-compiler python3-pil
```

Run these commands from the checkout in an interactive terminal in the build
VM. They build a peripheral image for use over Wi-Fi.

```bash
./build.sh fetch
PROFILE=peripherals JOBS=8 ./build.sh kernel
sudo env PROFILE=peripherals OUTPUT_DIR=.build/personalized ./build.sh image --provision
PROFILE=peripherals OUTPUT_DIR=.build/personalized ./build.sh audit
```

At the build prompts, enter the username and password you want to use for SSH,
then enter your Wi-Fi SSID and WPA Personal password. Password entry is hidden.
Leave the SSID blank to use Ethernet with the peripheral profile, or use
`PROFILE=base` in all three profile-specific commands to build an Ethernet-only
image. Keep the raw and compressed images private because they contain the
account password hash and any saved Wi-Fi credential.

## Flash and connect over SSH

1. Open `.build/personalized/peripherals/` or `.build/personalized/base/` for the
   profile you built. Run `sha256sum -c SHA256SUMS` to verify the files.
2. Copy the raw `.img` to Windows and select it in Rufus. On WSL, run
   `explorer.exe .` from the image directory to open it in Windows File Explorer.
3. Select a spare microSD card of at least 16 GB. Check the device in Rufus
   before writing.
4. With the board powered off, insert the card. If using Ethernet, plug in the
   network cable. Power on the board. On first boot, the board attempts to
   join the saved Wi-Fi network if configured, uses DHCP to get an IP address,
   and generates its SSH host keys.
5. Find `rdkx5` in your router's DHCP leases. From your computer on the same
   network, connect using your configured username and the board's IP address.

```bash
ssh yourname@BOARD_IP
```

Enter your account password for SSH. From the SSH session, run
`nmcli device status` to check the network and `sudo apt-get update` to verify
access to the signed Ubuntu feeds. Use `sudo -i` with the same account password
when you need a root shell.

To roll back, power off and put the stock microSD card back in the board.

## Build settings

An Ubuntu 26.04 ARM64 VM can run the image stage directly. Give it a copy of the
checkout, `.build/inputs/`, and `.build/kernel/` from the cross-compile host.
Install the image and audit tools in that VM.

| Setting | Default | Purpose |
| --- | --- | --- |
| `PROFILE` | `base` | Select `base` or `peripherals` for the kernel, image, and audit stages. |
| `JOBS` | Host CPU count | Control kernel compile parallelism. |
| `WORK_DIR` | `.build` | Store downloaded inputs and intermediate files. |
| `OUTPUT_DIR` | `dist` | Store each candidate under its profile name. Use a new output directory for a rebuild. |
| `OVAL_FILE` | Unset | Pass an absolute path to decompressed Canonical OVAL XML for the audit stage. |

An image built without `--provision` uses first-boot enrollment for `rdk` over
the debug serial console at 115200 baud.

## Build inputs and outputs

[Source pins](config/sources.tsv) record vendor commits and archive digests.
[BPU asset pins](config/assets.tsv) record fixture URLs and digests.
[`build.sh`](build.sh) pins the Ubuntu Base digest and the signed archive
snapshot used during assembly. On-device APT uses the live signed Ubuntu feeds.
Host tool versions can affect the output bytes.

Each `<OUTPUT_DIR>/<profile>/` directory contains the raw and
Zstandard-compressed images, checksums, package and kernel manifests, a
CycloneDX SBOM, and audit reports. Git ignores `.build/` and `dist/`. When using
custom output paths, keep generated files outside the checkout.

## Peripheral checks

For IMX219 capture, connect the sensor to CAM0 with the board powered off. On
the peripheral candidate, create `/boot/enable-imx219-cam0` as root and reboot.
Use `v4l2-ctl --list-devices` to identify its video node. Replace
`/dev/videoN` with that node in the following commands.

```bash
v4l2-ctl -d /dev/videoN --list-formats-ext
v4l2-ctl -d /dev/videoN --stream-mmap --stream-count=1 --stream-to=frame.raw
```

Remove `/boot/enable-imx219-cam0` and reboot to return to the default device tree.

Run the BPU smoke test while logged in as the board administrator. The command
runs the test as that account in a private network namespace. The expected
result for the pinned MobileNetV4 fixture is ImageNet class 24.

```bash
sudo systemd-run --wait --pipe \
  -p "User=$(id -un)" -p PrivateNetwork=yes -p NoNewPrivileges=yes \
  -p ProtectSystem=strict -p ProtectHome=yes \
  /usr/local/bin/rdkx5-bpu-smoke
```
