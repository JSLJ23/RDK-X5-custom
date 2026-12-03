# Ubuntu 26.04 for RDK X5

Build headless ARM64 microSD images for the D-Robotics RDK X5 development
board. The images combine Ubuntu Base 26.04.1 with a pinned X5 Linux 6.1.83
kernel and upstream security backports. The board uses its existing NAND boot
firmware.

## Images

| Profile | Includes | Raw image path after building |
| --- | --- | --- |
| `base` | Serial console, USB, and Ethernet | `dist/base/rdkx5-ubuntu-26.04.1-arm64-base.img` |
| `peripherals` | Base features, Wi-Fi, opt-in IMX219 on CAM0, and a BPU smoke test | `dist/peripherals/rdkx5-ubuntu-26.04.1-arm64-peripherals.img` |

Start with the base image for the first boot test. Both profiles are candidates
pending [on-board validation and security review](SECURITY.md).

## Flash and boot

1. From the image directory, run `sha256sum -c SHA256SUMS` to verify the files.
2. Copy the raw `.img` to Windows and select it in Rufus. On WSL, run
   `explorer.exe .` from the image directory to open it in Windows File Explorer.
3. Select a spare microSD card of at least 16 GB. Check the device in Rufus
   before writing.
4. With the board powered off, insert the card and connect the debug serial
   port at 115200 baud. On first boot, set a password for the local `rdk`
   administrator. Subsequent boots use the regular login prompt.
5. Run `nmcli device status` to check the network. Ethernet uses DHCP.
   On the peripheral image, join Wi-Fi with
   `sudo nmcli --ask device wifi connect 'your-ssid'`.
   Run `sudo apt-get update` to verify access to the signed Ubuntu feeds.

To roll back, power off and put the stock microSD card back in the board.

## Build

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

Run from the checkout. Fetch and cross-compile as a regular user. Image assembly
needs root access inside the build VM.

```bash
./build.sh fetch
JOBS=8 ./build.sh kernel
sudo ./build.sh image
./build.sh audit
```

Use the same stages for the peripheral profile after preparing the base
candidate.

```bash
PROFILE=peripherals JOBS=8 ./build.sh kernel
sudo env PROFILE=peripherals ./build.sh image
PROFILE=peripherals ./build.sh audit
```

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

## Build inputs and outputs

[Source pins](config/sources.tsv) record vendor commits and archive digests.
[BPU asset pins](config/assets.tsv) record fixture URLs and digests.
[`build.sh`](build.sh) pins the Ubuntu Base digest and the signed archive
snapshot used during assembly. On-device APT uses the live signed Ubuntu feeds.
Host tool versions can affect the output bytes.

Each `dist/<profile>/` directory contains the raw and Zstandard-compressed
images, checksums, package and kernel manifests, a CycloneDX SBOM, and audit
reports. Git ignores `.build/` and `dist/`. When using custom output paths,
keep generated files outside the checkout.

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

Run the BPU smoke test as the provisioned `rdk` account in a private network
namespace. The expected result for the pinned MobileNetV4 fixture is ImageNet
class 24.

```bash
sudo systemd-run --wait --pipe \
  -p User=rdk -p PrivateNetwork=yes -p NoNewPrivileges=yes \
  -p ProtectSystem=strict -p ProtectHome=yes \
  /usr/local/bin/rdkx5-bpu-smoke
```
