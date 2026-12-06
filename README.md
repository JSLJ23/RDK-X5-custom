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

## Build in QEMU

Use an Ubuntu 26.04 LTS x86-64 host with access to `/dev/kvm` and an Ubuntu
Server 26.04.1 LTS x86-64 guest. QEMU uses the host terminal as the guest's
serial console, including over an SSH session to a headless host. The host
installs QEMU and its required dependencies. The guest installs the GCC 16
ARM64 cross-compiler and runs every `build.sh` stage.

KVM lets the x86-64 guest run directly on the x86-64 host CPU. An ARM64 guest
on that host would require full-system ARM emulation.
[QEMU accelerators](https://www.qemu.org/docs/master/system/introduction.html#virtualisation-accelerators)

The cross-compiler runs on x86-64 and produces the ARM64 kernel and binaries.
During image assembly, `qemu-aarch64` runs ARM64 package setup programs inside
the target root filesystem. The audit reads the FAT and ext4 filesystems as
data, which works on either CPU architecture. Boot testing the finished
microSD image happens on the RDK X5.

| Where you type | What you run there |
| --- | --- |
| Ubuntu host terminal | Install QEMU, start the VM, and copy files over SSH. |
| Ubuntu guest serial console or SSH session | Install the build tools and run `build.sh`. |
| Windows | Open the finished `.img` in Rufus. |

### Install QEMU on the host

Run this once in the **Ubuntu host terminal**.

```bash
sudo apt-get update
sudo apt-get install --no-install-recommends qemu-system-x86 qemu-utils
mkdir -m 700 -p ~/rdkx5-vm
if [ ! -e ~/rdkx5-vm/builder.qcow2 ]; then
  qemu-img create -f qcow2 ~/rdkx5-vm/builder.qcow2 40G
fi
```

The setup steps create these files under your **host** home directory,
outside the repo checkout.

| Host path | Purpose |
| --- | --- |
| `~/rdkx5-vm/ubuntu-26.04.1-live-server-amd64.iso` | Download this Ubuntu Server installer in the next step. |
| `~/rdkx5-vm/amd64/{linux,initrd}` | Extract these two files from the matching Ubuntu netboot archive to start the installer over serial. |
| `~/rdkx5-vm/builder.qcow2` | The `qemu-img create` command above creates this 40 GiB virtual disk. It holds the guest OS, compilers, checkout, and build files. |

The virtual disk file grows as the guest writes to it. Allow room on the host
for the installer files, virtual disk, and finished images you copy out.

### Install Ubuntu in the guest

In the **Ubuntu host terminal**, use `wget` to download the Ubuntu Server
installer and the matching netboot archive. Extract the installer kernel and
initrd so QEMU can pass the serial-console setting at boot.
[Ubuntu 26.04 LTS downloads](https://releases.ubuntu.com/26.04/)

```bash
cd ~/rdkx5-vm
wget -c https://releases.ubuntu.com/26.04/ubuntu-26.04.1-live-server-amd64.iso \
  https://releases.ubuntu.com/26.04/ubuntu-26.04.1-netboot-amd64.tar.gz
tar -xzf ubuntu-26.04.1-netboot-amd64.tar.gz ./amd64/linux ./amd64/initrd
```

Launch the installer from the **Ubuntu host terminal**.

```bash
qemu-system-x86_64 -accel kvm -cpu host -m 8G -smp 4 -nographic \
  -drive "file=$HOME/rdkx5-vm/builder.qcow2,format=qcow2" \
  -nic user,hostfwd=tcp:127.0.0.1:2222-:22 \
  -cdrom "$HOME/rdkx5-vm/ubuntu-26.04.1-live-server-amd64.iso" \
  -kernel "$HOME/rdkx5-vm/amd64/linux" -initrd "$HOME/rdkx5-vm/amd64/initrd" \
  -append 'boot=casper console=ttyS0,115200n8' -no-reboot
```

The installer opens in the same terminal. Choose **Continue in basic mode**
on the serial console screen. Use the arrow keys, Tab, and Enter to navigate.
[Ubuntu serial installer guide](https://canonical-subiquity.readthedocs-hosted.com/en/latest/tutorial/operate-server-installer.html#running-the-installer-over-a-serial-port)

1. In guided storage, select **Use an entire disk**, choose the VM's 40 GiB
   disk, and clear **Set up this disk as an LVM group** so the guest can use
   the full disk for builds. [Ubuntu storage guide](https://canonical-subiquity.readthedocs-hosted.com/en/latest/howto/configure-storage.html)
2. Create the guest user `builder` and set its password.
3. Select **Install OpenSSH server** and allow password authentication for
   file transfers from the host.
4. When installation finishes, choose reboot and press Enter if prompted to
   remove the installation medium. QEMU exits.

### Boot the installed guest

Run this from the **Ubuntu host terminal** to start the VM from its virtual
disk. Use this command again for later builds.

```bash
qemu-system-x86_64 -accel kvm -cpu host -m 8G -smp 4 -nographic \
  -drive "file=$HOME/rdkx5-vm/builder.qcow2,format=qcow2" \
  -nic user,hostfwd=tcp:127.0.0.1:2222-:22
```

Log in as `builder` at the Ubuntu `login:` prompt in the terminal running
QEMU. You can also use `ssh -p 2222 builder@127.0.0.1` from a second host
terminal. The port forward listens on the host's loopback address.
[QEMU networking documentation](https://www.qemu.org/docs/master/system/qemu-manpage.html)

### Copy the repo into the guest

Keep QEMU open. From the checkout in a **second Ubuntu host terminal**, use
the host's existing SSH client to copy the build files and any local edits
into `/home/builder/Projects/RDK-X5-custom/` in the guest.

```bash
cd ~/Projects/RDK-X5-custom
tar -czf - build.sh config patches scripts README.md SECURITY.md |
  ssh -p 2222 builder@127.0.0.1 \
    'mkdir -p ~/Projects/RDK-X5-custom && tar -xzf - -C ~/Projects/RDK-X5-custom'
```

### Install the build tools in the guest

Run these commands in the **guest serial console or guest SSH session**. The
package list requires Ubuntu's `universe` repository. `qemu-user-binfmt`
registers the ARM64 emulator inside the guest.
[Ubuntu QEMU package](https://packages.ubuntu.com/resolute/qemu-user-binfmt)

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
prints nothing.

### Build the microSD image in the guest

In the **guest terminal**, open the copied checkout and run the four stages.
`fetch` downloads the inputs, `kernel` compiles for ARM64, `image` creates the
microSD file, and `audit` verifies it.

```bash
cd ~/Projects/RDK-X5-custom
./build.sh fetch
PROFILE=peripherals ./build.sh kernel
sudo env PROFILE=peripherals OUTPUT_DIR=.build/personalized ./build.sh image --provision
PROFILE=peripherals OUTPUT_DIR=.build/personalized ./build.sh audit
```

`--provision` prepares SSH for first boot. Enter the username and password you
want to use on the board, followed by your Wi-Fi SSID and WPA Personal password.
Password entry is hidden. Leave the SSID blank to use Ethernet with the
peripheral profile, or use `PROFILE=base` in all three profile-specific commands
to build an Ethernet-only image. Keep the raw and compressed images private
because they contain the account password hash and any saved Wi-Fi credential.

The guest login password is set in the Ubuntu Server installer. The
`--provision` prompts set the account on the RDK X5.

### Copy the image back to the host

After the audit passes, use the **Ubuntu host terminal** to copy the guest's
output folder into `~/rdkx5-flash/` on the host and verify the checksums.
Use `base` in place of `peripherals` for a base build.

```bash
mkdir -m 700 -p ~/rdkx5-flash
scp -P 2222 -r builder@127.0.0.1:Projects/RDK-X5-custom/.build/personalized/peripherals ~/rdkx5-flash/
cd ~/rdkx5-flash/peripherals
sha256sum -c SHA256SUMS
```

For the peripherals build, the Rufus file on the host is
`~/rdkx5-flash/peripherals/rdkx5-ubuntu-26.04.1-arm64-peripherals.img`.

## Flash and connect over SSH

1. Transfer the verified raw `.img` from the Ubuntu host to your Windows
   computer and select it in Rufus.
2. Select a spare microSD card of at least 16 GB. Check the device in Rufus
   before writing.
3. With the board powered off, insert the card. If using Ethernet, plug in the
   network cable. Power on the board. On first boot, the root partition and
   filesystem expand to use the available space on the microSD card using
   tools already installed in the image. The board also attempts to join the
   saved Wi-Fi network if configured, uses DHCP to get an IP address, and
   generates its SSH host keys.
4. Find `rdkx5` in your router's DHCP leases. From your computer on the same
   network, connect using your configured username and the board's IP address.

```bash
ssh yourname@BOARD_IP
```

Enter your account password for SSH. From the SSH session, run `df -h /` to
check the expanded root filesystem. If expansion fails, check
`sudo journalctl -b -u rdkx5-grow-root.service`. Run `nmcli device status` to
check the network and `sudo apt-get update` to verify access to the signed
Ubuntu feeds. Use `sudo -i` with the same account password when you need a root
shell.

To roll back, power off and put the stock microSD card back in the board.

## Build settings

| Setting | Default | Purpose |
| --- | --- | --- |
| `PROFILE` | `base` | Select `base` or `peripherals` for the kernel, image, and audit stages. |
| `JOBS` | Guest CPU count | Control kernel compile parallelism. |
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
