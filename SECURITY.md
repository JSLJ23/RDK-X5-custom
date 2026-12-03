# Security review

The 3 December 2026 candidates passed host-side image checks. The Canonical
offline package scan for those builds reported zero high or critical matches,
114 medium, seven low, and 11 negligible. The results apply to the installed
Ubuntu packages and the scanned feed. The custom X5 kernel and opaque
components require their own review.

## Build controls

- Verify the Ubuntu Base digest against Canonical's signed checksum and the
  pinned signing key fingerprint. APT verifies signed archive indices and
  package digests.
- Pin vendor repositories to a commit and archive SHA-256. The X5 kernel
  commit is unsigned upstream.
- Cross-compile vendor source as a regular user. Copy the selected peripheral
  firmware and libraries as data, with their origins and digests in the image
  inventory.
- Apply the Linux 6.1 stable Copy Fail patch series and adjacent AEAD fixes
  from `patches/`. The shipped kernel configurations disable the userspace
  AEAD, ESP, and RxRPC interfaces. The vendor tree already contains the
  verdict checks relevant to CVE-2024-1086.
- Inventory packages, enabled units, SysV scripts, cron entries, set-ID
  executables, file capabilities, and vendor payloads.

## Open findings

| Component | Evidence and remaining work |
| --- | --- |
| NAND boot firmware and SoC ROM | Record the firmware version from the board's boot log. The image audit covers software on the microSD card. |
| Wi-Fi firmware | The peripheral image includes opaque AIC8800 and Broadcom radio files. Identify the chipset and firmware loaded by the board, then test association and traffic. |
| BPU kernel module | The module wraps a pinned precompiled D-Robotics object. Review its symbols and interfaces, then record module load and inference on the board. |
| BPU user libraries | `libcnn_intf.so.1` and `libdnn.so` import `system()`. Static review found a process-signalling command and diagnostic snapshot shell calls in `libcnn_intf.so.1`. Verify when those paths run. The smoke test runs as the board administrator in a private network namespace. |
| X5 kernel and vendor source | Reconcile the vendor delta with Linux 6.1 stable fixes and vendor advisories, including applicable high and critical CVEs. |

## Repeat the image audit in the VM

From the guest checkout, run `./build.sh audit` for the base profile or
`PROFILE=peripherals ./build.sh audit` for the peripheral profile. Set
`OUTPUT_DIR` to the directory used for image assembly
(`.build/personalized` in the README walkthrough). The audit verifies image
checksums, partition layout, filesystem integrity, and boot files.

For the Ubuntu package scan, install `openscap-scanner` in the guest and
download and decompress the
[Canonical Resolute CVE OVAL feed](https://security-metadata.canonical.com/oval/com.ubuntu.resolute.cve.oval.xml.bz2).
Pass its absolute path to the audit command.

```bash
PROFILE=peripherals OUTPUT_DIR=.build/personalized \
  OVAL_FILE="$PWD/.build/resolute-cve.oval.xml" ./build.sh audit
```

Each profile's output includes `audit.md`, raw OpenSCAP results, the feed
digest, and `ubuntu-oval-findings.tsv` when the package scan runs. The TSV
reports positive package tests for each CVE. Review the installed versions and
severity alongside the raw results, which retain the stock Ubuntu kernel tests.

## On-board acceptance

- Record the board revision, NAND boot firmware version, image SHA-256,
  `/etc/os-release`, `uname -r`, and serial logs from a cold boot and reboot.
- Verify serial enrollment, Ethernet, Wi-Fi, and signed Ubuntu updates.
  Record the active services, timers, and listeners from `sudo ss -lntup`.
- Capture traffic from the gateway or access point across first boot,
  30 minutes idle, package updates, BPU inference, and camera capture.
  Match unexpected flows to a process or feature.
- Confirm BPU inference produces class 24. Keep IMX219 validation pending
  until the reference sensor is available for frame capture.

Keep candidate status until the hardware checks pass, network flows are
accounted for, and applicable high and critical findings are resolved.
