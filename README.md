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

## Choose where to build

Use Ubuntu 26.10 on x86-64 with at least 20 GB of free space. It provides the
GCC 16.2 ARM64 cross-compiler and GNU binutils 2.47.

| Where you type | What you run there |
| --- | --- |
| Ubuntu 26.10 WSL2 terminal | Install the build tools and run `build.sh` for a direct WSL2 build. |
| Existing WSL2 terminal, when using a separate VM | Start the optional QEMU VM and copy files between WSL2 and the guest. |
| Ubuntu 26.10 login prompt inside the QEMU window | Install the build tools and run `build.sh` for a VM build. |
| Windows | Open the finished `.img` in Rufus. |

For a direct build, follow the WSL2 setup below. If you prefer a separate
guest, start with [Optional QEMU build VM](#optional-qemu-build-vm) and then
return to [Install the build tools](#install-the-build-tools).

### Set up Ubuntu on WSL2

Open your Ubuntu 26.10 WSL2 terminal. If you need to install it, download
`ubuntu-26.10-wsl-amd64.wsl` on Windows and double-click it to set up Ubuntu.
Create a Linux username and password when prompted.
[Ubuntu 26.10 downloads](https://releases.ubuntu.com/26.10/)
· [Ubuntu WSL installation guide](https://ubuntu.com/wsl/docs/latest/howto/install-ubuntu-wsl2/)

If the repo is in another WSL distro, transfer an archive so the local source
and patches come with it. Replace `YOUR_WINDOWS_USER` with the name of your
Windows user folder. Run this from the repo in your **current WSL2 terminal**.

```bash
cd ~/Projects/RDK-X5-custom
tar -czf '/mnt/c/Users/YOUR_WINDOWS_USER/Downloads/rdkx5-source.tar.gz' \
  build.sh config patches scripts README.md SECURITY.md
```

Then run this in the **Ubuntu 26.10 WSL2 terminal**. If the repo is already in
that distro, open the existing checkout.

```bash
mkdir -p ~/Projects/RDK-X5-custom
tar -xzf '/mnt/c/Users/YOUR_WINDOWS_USER/Downloads/rdkx5-source.tar.gz' \
  -C ~/Projects/RDK-X5-custom
```

### Install the build tools

Run these commands in the **Ubuntu 26.10 terminal where you will build**. That
is either the WSL2 terminal or the Ubuntu shell inside the separate VM.
`qemu-user-binfmt` lets the x86-64 builder run the ARM64 package setup programs
while assembling the image. It works in the background in the same terminal.
[Ubuntu QEMU package](https://packages.ubuntu.com/stonking/qemu-user-binfmt)

```bash
sudo apt-get update
sudo apt-get install build-essential gcc-16-aarch64-linux-gnu \
  binutils-aarch64-linux-gnu libc6-dev-arm64-cross libstdc++6-arm64-cross \
  patch bison flex bc libelf-dev libssl-dev curl gpgv kmod qemu-user-binfmt \
  u-boot-tools dosfstools mtools e2fsprogs fdisk util-linux rsync zstd \
  libcap2-bin device-tree-compiler python3-pil
sudo systemctl restart systemd-binfmt
cat /proc/sys/fs/binfmt_misc/qemu-aarch64
sudo unshare --mount --propagation private -- true
```

The `cat` output should start with `enabled`. A successful `unshare` check
prints nothing. If your WSL distro needs systemd enabled, follow Microsoft's
instructions. [WSL systemd setup](https://learn.microsoft.com/en-us/windows/wsl/systemd/)

### Build the microSD image

In the **same Ubuntu terminal**, open the checkout and run the four build
stages. `fetch` downloads the inputs, `kernel` compiles for ARM64, `image`
creates the microSD file, and `audit` verifies it.

```bash
cd ~/Projects/RDK-X5-custom
./build.sh fetch
PROFILE=peripherals JOBS=8 ./build.sh kernel
sudo env PROFILE=peripherals OUTPUT_DIR=.build/personalized ./build.sh image --provision
PROFILE=peripherals OUTPUT_DIR=.build/personalized ./build.sh audit
```

`--provision` prepares SSH for first boot. Enter the username and password you
want to use on the board, followed by your Wi-Fi SSID and WPA Personal password.
Password entry is hidden. Leave the SSID blank to use Ethernet with the
peripheral profile, or use `PROFILE=base` in all three profile-specific commands
to build an Ethernet-only image. Keep the raw and compressed images private
because they contain the account password hash and any saved Wi-Fi credential.

For `peripherals`, the Rufus file is
`.build/personalized/peripherals/rdkx5-ubuntu-26.04.1-arm64-peripherals.img`
inside the checkout where you ran the build.

## Flash and connect over SSH

1. For a direct WSL2 build, go to `.build/personalized/peripherals/` or
   `.build/personalized/base/` in the checkout. Run `sha256sum -c SHA256SUMS`
   to verify the files, then `explorer.exe .` to open the directory in Windows.
   For a VM build, follow [Copy the image back to WSL2](#copy-the-image-back-to-wsl2)
   to verify and open the transferred copy.
2. Use the raw `.img` file in Rufus on Windows.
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

## Optional QEMU build VM

In this setup, your existing Ubuntu WSL2 terminal is the **host**. It runs
`qemu-system-x86_64`, which opens a separate Ubuntu **guest** in a window.
The guest runs `build.sh` and has its own files and Linux account. Its files
are stored in the host's `builder.qcow2` virtual disk. Use `scp` below to put
a copy of the repo into the guest and get the microSD image back out.

### Start the VM from WSL2

From **the WSL2 host terminal**, install the full-system QEMU tools and make
a virtual disk. The QEMU window uses WSL's Linux GUI support.
[WSL GUI setup](https://learn.microsoft.com/en-us/windows/wsl/tutorials/gui-apps)

```bash
sudo apt-get update
sudo apt-get install qemu-system-x86 qemu-system-gui qemu-utils openssh-client
mkdir -p ~/rdkx5-vm
qemu-img create -f qcow2 ~/rdkx5-vm/builder.qcow2 40G
```

Put `ubuntu-26.10-live-server-amd64.iso` in `~/rdkx5-vm/` on WSL2. Launch
the installer from the **WSL2 host terminal**.
[Ubuntu 26.10 downloads](https://releases.ubuntu.com/26.10/)

```bash
qemu-system-x86_64 -accel tcg -cpu max -m 8G -smp 4 -display gtk \
  -drive "file=$HOME/rdkx5-vm/builder.qcow2,format=qcow2" \
  -nic user,hostfwd=tcp:127.0.0.1:2222-:22 \
  -cdrom "$HOME/rdkx5-vm/ubuntu-26.10-live-server-amd64.iso" -boot d -no-reboot
```

The **QEMU window** shows the Ubuntu Server text installer. In that window,
install to the virtual disk, create the Linux user `builder`, and select
**Install OpenSSH server** with password authentication so you can copy files
over SSH. When the installer finishes, choose reboot and press Enter if it
asks about the installation medium. The QEMU process exits. Start the VM
again from the **WSL2 host terminal** with this command.

```bash
qemu-system-x86_64 -accel tcg -cpu max -m 8G -smp 4 -display gtk \
  -drive "file=$HOME/rdkx5-vm/builder.qcow2,format=qcow2" \
  -nic user,hostfwd=tcp:127.0.0.1:2222-:22
```

The QEMU window now shows an Ubuntu `login:` prompt. Log in as `builder` with
the password you set in the installer. This is your **VM terminal**. The port
forward lets `scp` in the WSL2 host terminal reach the guest at `127.0.0.1:2222`.
[QEMU networking documentation](https://www.qemu.org/docs/master/system/qemu-manpage.html)

### Copy the repo into the VM

Keep QEMU open. From your checkout in a **second WSL2 host terminal**, archive
the source and copy it into the guest. The archive includes your local changes
to the build scripts and patches.

```bash
cd ~/Projects/RDK-X5-custom
tar -czf ~/rdkx5-source.tar.gz build.sh config patches scripts README.md SECURITY.md
scp -P 2222 ~/rdkx5-source.tar.gz builder@127.0.0.1:
```

In the **VM terminal**, unpack the archive into the guest's home directory.

```bash
mkdir -p ~/Projects/RDK-X5-custom
tar -xzf ~/rdkx5-source.tar.gz -C ~/Projects/RDK-X5-custom
```

Stay in the VM terminal for [Install the build tools](#install-the-build-tools)
and [Build the microSD image](#build-the-microsd-image). The installer password
gets you into this VM. The `--provision` prompts set the account on the RDK X5.
Repeat the archive and copy steps to bring later edits from WSL2 into the VM.

### Copy the image back to WSL2

After the audit passes, use the **WSL2 host terminal** to copy the guest's entire
peripheral output folder. Use `base` in place of `peripherals` for a base build.
Windows can open the WSL2 copy via File Explorer. Select its raw `.img` in Rufus.

```bash
mkdir -p ~/rdkx5-flash
scp -P 2222 -r builder@127.0.0.1:Projects/RDK-X5-custom/.build/personalized/peripherals ~/rdkx5-flash/
cd ~/rdkx5-flash/peripherals
sha256sum -c SHA256SUMS && explorer.exe .
```

## Build settings

An Ubuntu 26.04 ARM64 VM can run the image stage directly. Give it a copy of the
checkout, `.build/inputs/`, and `.build/kernel/` from the cross-compile host.
Install the image and audit tools in that VM.

| Setting | Default | Purpose |
| --- | --- | --- |
| `PROFILE` | `base` | Select `base` or `peripherals` for the kernel, image, and audit stages. |
| `JOBS` | Host CPU count | Control kernel compile parallelism. |
| `KERNEL_CC` | `aarch64-linux-gnu-gcc-16` | Select the ARM64 C compiler. |
| `WORK_DIR` | `.build` | Store downloaded inputs and intermediate files. |
| `OUTPUT_DIR` | `dist` | Store each candidate under its profile name. Use a new output directory for a rebuild. |
| `OVAL_FILE` | Unset | Pass an absolute path to decompressed Canonical OVAL XML for the audit stage. |

An image built without `--provision` uses first-boot enrollment for `rdk` over
the debug serial console at 115200 baud.

## Build inputs and outputs

[Source pins](config/sources.tsv) record vendor commits and archive digests.
[BPU asset pins](config/assets.tsv) record fixture URLs and digests.
[`build.sh`](build.sh) pins the Ubuntu Base digest. Each image build fetches
current packages from the signed Ubuntu 26.04 release, updates, and security
repositories. The board uses those same repositories for updates. The package
manifest and `toolchain.txt` record the versions used to build the image.

Each `<OUTPUT_DIR>/<profile>/` directory contains the raw and
Zstandard-compressed images, checksums, package and kernel manifests, a
CycloneDX SBOM, and audit reports. Git ignores `.build/` and `dist/`. Put other
output directories outside the checkout.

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
