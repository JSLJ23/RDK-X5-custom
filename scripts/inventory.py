"""Record inputs, executable surfaces, and installed packages for a candidate."""

import hashlib
import json
import os
import stat
import subprocess
import sys
from pathlib import Path
from urllib.parse import quote

root, artifacts = (Path(path) for path in sys.argv[1:])
profile = os.environ["RDK_IMAGE_PROFILE"]


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def write_json(name, content):
    (artifacts / name).write_text(json.dumps(content, indent=2) + "\n")


def relative(path):
    return "/" + path.relative_to(root).as_posix()


def component(kind, name, version, **fields):
    return {"type": kind, "name": name, "version": version, **fields}


packages = []
for row in (artifacts / "ubuntu-packages.tsv").read_text().splitlines():
    name, version, arch = row.split("\t")
    if arch not in {"arm64", "all"}:
        raise SystemExit(f"Unexpected package architecture: {name} ({arch})")
    name = name.split(":")[0]
    purl = f"pkg:deb/ubuntu/{name}@{quote(version, safe='')}?arch={arch}&distro=resolute"
    packages.append(component("library", name, version, purl=purl))

kernel = (artifacts / "kernel.release").read_text().strip()
components = [
    component("operating-system", "Ubuntu", "26.04.1"),
    component("operating-system", "D-Robotics X5 Linux", kernel),
    *packages,
]

privileged = []
startup = {}
vendor_files = []
provenance = {
    "libdnn.so": "x5-hobot-dnn",
    "libhbrt_bayes_aarch64.so": "x5-hobot-dnn",
    "libcnn_intf.so.1": "x5-hobot-multimedia",
    "libhbmem.so.1": "x5-hobot-multimedia",
    "libalog.so.1": "x5-hobot-multimedia",
    "bpu_hw_io_x5.ko": "x5-hobot-drivers",
    "model.bin": "D-Robotics Model Zoo model",
    "fixture.nv12": "D-Robotics Model Zoo test image, converted to NV12",
    "bpu-smoke": "Project smoke-test source",
}
for parent, dirs, files in os.walk(root, followlinks=False):
    dirs.sort()
    for name in sorted([*dirs, *files]):
        path = Path(parent, name)
        target = relative(path)
        info = path.lstat()
        if target.startswith("/etc/systemd/system/") and path.is_symlink():
            startup[target] = os.readlink(path)
        if stat.S_ISREG(info.st_mode) and info.st_mode & (stat.S_ISUID | stat.S_ISGID):
            privileged.append({"path": target, "mode": oct(info.st_mode & 0o7777)})
        if stat.S_ISREG(info.st_mode) and (
            target.startswith(
                ("/usr/lib/rdkx5/", "/vendor/etc/firmware/", "/usr/lib/firmware/brcm/")
            )
            or (target.endswith("/bpu_hw_io_x5.ko") and "/lib/modules/" in target)
        ):
            digest_sha256 = digest(path)
            source = provenance.get(name, "x5-hobot-wifi")
            vendor_files.append({"path": target, "source": source, "sha256": digest_sha256})

capabilities = subprocess.run(
    ["getcap", "-r", str(root)], check=True, capture_output=True, text=True
).stdout.replace(str(root), "").splitlines()

for binary in vendor_files:
    components.append(
        component(
            "file",
            binary["path"],
            binary["sha256"],
            hashes=[{"alg": "SHA-256", "content": binary["sha256"]}],
        )
    )

write_json(
    "sbom.cdx.json",
    {
        "bomFormat": "CycloneDX",
        "specVersion": "1.6",
        "version": 1,
        "metadata": {
            "component": component("operating-system", "RDK X5 Ubuntu", f"26.04.1-{profile}")
        },
        "components": components,
    },
)

apt_sources = sorted(
    relative(path)
    for path in (root / "etc/apt/sources.list.d").iterdir()
    if path.suffix in {".list", ".sources"}
)
expected_sources = ["/etc/apt/sources.list.d/ubuntu.sources"]
if apt_sources != expected_sources or (root / "etc/apt/sources.list").exists():
    raise SystemExit(f"Unexpected APT sources: {apt_sources}")

shadow = root / "etc/shadow"
unlocked = [
    entry.split(":", 2)[0]
    for entry in shadow.read_text().splitlines()
    if not entry.split(":", 2)[1].startswith(("!", "*"))
]
expected_unlocked = []
if os.environ.get("RDK_IMAGE_PROVISION"):
    state = root / "var/lib/rdkx5/console-provisioned"
    expected_unlocked = [state.read_text().strip()]
if unlocked != expected_unlocked:
    raise SystemExit(f"Expected unlocked accounts {expected_unlocked}, found {unlocked}")

write_json(
    "image-inventory.json",
    {
        "profile": profile,
        "kernel": kernel,
        "apt_sources": apt_sources,
        "enabled_systemd_links": startup,
        "sysv_init_scripts": sorted(relative(path) for path in (root / "etc/init.d").glob("*")),
        "cron_entries": sorted(relative(path) for path in (root / "etc").glob("cron*/*")),
        "set_id": privileged,
        "capabilities": sorted(capabilities),
        "vendor_files": vendor_files,
    },
)
