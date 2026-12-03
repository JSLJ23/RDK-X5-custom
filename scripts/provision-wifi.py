import re
import sys
import uuid
from getpass import getpass
from pathlib import Path


def provision_wifi(directory):
    ssid = input("Wi-Fi SSID (Enter for Ethernet only): ").encode("utf-8")
    if not ssid:
        return
    if len(ssid) > 32:
        raise SystemExit("Wi-Fi SSID must be at most 32 bytes")

    password = getpass("Wi-Fi password: ")
    if not re.fullmatch(r"[ -~]{8,63}|[0-9a-fA-F]{64}", password):
        raise SystemExit("Use an 8–63 character Wi-Fi passphrase or a 64-digit hexadecimal PSK")

    # NetworkManager accepts SSIDs as byte lists. Escape the password as a GLib string.
    ssid_bytes = ";".join(map(str, ssid)) + ";"
    psk = password.replace("\\", "\\\\").replace(" ", "\\s")
    profile = f"""[connection]
id=rdkx5-wifi
uuid={uuid.uuid4()}
type=wifi
autoconnect=true

[wifi]
mode=infrastructure
ssid={ssid_bytes}

[wifi-security]
key-mgmt=wpa-psk
psk={psk}

[ipv4]
method=auto

[ipv6]
method=auto
"""
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (directory / "rdkx5-wifi.nmconnection").open("x", encoding="utf-8") as stream:
        stream.write(profile)


if __name__ == "__main__":
    provision_wifi(Path(sys.argv[1]))
