#!/usr/bin/env bash
set -euo pipefail

export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
umask 077

usage() {
    printf 'Usage: sudo bash %s [seconds]\n' "${0##*/}"
    printf 'Default capture: 300 seconds. Reports are saved in the current directory.\n'
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    usage
    exit 0
fi

duration=${1:-300}
if (( $# > 1 )) || [[ ! $duration =~ ^[1-9][0-9]{0,4}$ ]] || (( duration > 86400 )); then
    usage >&2
    exit 2
fi
if (( EUID != 0 )); then
    printf 'Run this script with sudo on the RDK X5.\n' >&2
    exit 1
fi
report_dir=$(mktemp -d -- "$PWD/rdkx5-audit.XXXXXX")
capture_pid=
packet_limit=100000
trap 'if [[ -n $capture_pid ]]; then
    kill -TERM "$capture_pid" 2>/dev/null || true
    wait "$capture_pid" 2>/dev/null || true
fi' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

run_check() {
    local status=0
    printf '\n$'
    printf ' %q' "$@"
    printf '\n'
    "$@" || status=$?
    if (( status != 0 )); then
        printf '[exit %s]\n' "$status"
        printf '%s\t%s\t%s\n' "$(date -Is)" "$status" "$*" >> "$report_dir/check-errors.tsv"
    fi
}

record_processes() {
    local entry exe owner digest
    local -A owners=()
    run_check ps -e -o pid,ppid,euid,stat,lstart,comm
    printf '\n%s\t%s\t%s\t%s\n' PID EXECUTABLE PACKAGE SHA256
    for entry in /proc/[0-9]*; do
        exe=$(readlink -- "$entry/exe" 2>/dev/null) || continue
        if [[ ! ${owners[$exe]+known} ]]; then
            owner=$(dpkg-query -S -- "$exe" 2>/dev/null) || owner=
            if [[ -z $owner && $exe == /usr/* ]]; then
                owner=$(dpkg-query -S -- "${exe#/usr}" 2>/dev/null) || owner=
            fi
            owners[$exe]=${owner%%: /*}
        fi
        digest=$(sha256sum -- "$entry/exe" 2>/dev/null) || digest=
        digest=${digest%% *}
        printf '%s\t%q\t%s\t%s\n' "${entry##*/}" "$exe" \
            "${owners[$exe]:-unowned}" "${digest:-unavailable}"
    done
}

record_network() {
    run_check ip -br address
    run_check ip -s link
    run_check ip -4 route show table all
    run_check ip -6 route show table all
    run_check ip -4 rule show
    run_check ip -6 rule show
    run_check ip neigh show
    run_check resolvectl status
    run_check ss -lntup
    run_check ss -ntaupe
    run_check ss -xap
    run_check lsns -t net -o NS,NPROCS,PID,USER
    if command -v nft >/dev/null; then
        run_check nft list ruleset
    else
        printf '\nnft unavailable. nftables rules were not collected.\n'
    fi
    local tool
    for tool in iptables-save ip6tables-save; do
        if command -v "$tool" >/dev/null; then
            run_check "$tool"
        else
            printf '\n%s unavailable. These rules were not collected.\n' "$tool"
        fi
    done
}

record_startup() {
    run_check systemctl list-unit-files --type=service,socket,timer,path --no-pager
    run_check systemctl list-units --all --type=service,socket --no-pager
    run_check systemctl list-timers --all --no-pager
    run_check systemctl list-sockets --all --no-pager
    run_check systemctl --failed --no-pager
    run_check lsmod
    local path
    for path in /etc/systemd/{system,user} /run/systemd/{system,transient} \
        /usr/local/lib/systemd/{system,user,system-generators,user-generators} \
        /etc/systemd/{system-generators,user-generators} /etc/cron* /var/spool/cron \
        /var/lib/systemd/linger /etc/init.d /etc/rc.local /etc/profile.d \
        /etc/NetworkManager/dispatcher.d /etc/network/if-*.d /etc/udev/rules.d \
        /etc/modules-load.d /etc/modprobe.d /etc/ld.so.preload \
        /root/.config/systemd/user /home/*/.config/systemd/user \
        /root/.ssh/authorized_keys* /home/*/.ssh/authorized_keys*; do
        if [[ -e $path || -L $path ]]; then
            run_check find "$path" -xdev \( -type f -o -type l \) -printf '%M %u:%g %p %l\n'
        fi
    done
    run_check awk -F: '{print $1, $3, $4, $6, $7}' /etc/passwd
    run_check last -ai -n 30
}

record_vendor_hashes() {
    local kernel path
    kernel=$(uname -r)
    printf 'Peripheral file hashes for kernel %s\n' "$kernel"
    for path in /usr/lib/rdkx5 /vendor/etc/firmware /usr/lib/firmware/brcm \
        "/usr/lib/modules/$kernel"/extra/bpu_hw_io_x5.ko* /usr/local/bin/rdkx5-bpu-smoke; do
        if [[ -e $path ]]; then
            run_check find "$path" -xdev -type f -exec sha256sum -- '{}' +
        fi
    done
}

printf 'Reports directory: %s\n' "$report_dir"
printf 'Started: %s\n' "$(date -Is)" > "$report_dir/REPORT.txt"
printf 'TIME\tSTATUS\tCOMMAND\n' > "$report_dir/check-errors.tsv"

{
    run_check uname -a
    run_check cat /etc/os-release
    if [[ -r /proc/device-tree/model ]]; then
        tr '\0' '\n' < /proc/device-tree/model
    fi
    run_check uptime
    run_check findmnt /
    run_check dpkg-query -W -f='${binary:Package}\t${Version}\t${db:Status-Abbrev}\n'
} > "$report_dir/system.txt" 2>&1

printf 'Checking the capture tool. APT setup traffic precedes capture.\n'
capture_status=unavailable
if ! command -v tcpdump >/dev/null; then
    if ! (export DEBIAN_FRONTEND=noninteractive
        apt-get -o APT::Update::Error-Mode=any update &&
            apt-get -y --no-install-recommends install tcpdump
    ) > "$report_dir/tool-install.log" 2>&1; then
        printf 'tcpdump installation failed. See tool-install.log.\n' >&2
    fi
fi

record_processes > "$report_dir/processes-before.txt" 2>&1
record_network > "$report_dir/network-before.txt" 2>&1

if command -v tcpdump >/dev/null; then
    printf 'Capturing IPv4, IPv6, and ARP traffic for up to %s seconds.\n' "$duration"
    tcpdump -i any -y LINUX_SLL2 -p -nn -tttt -q -l -s 96 -c "$packet_limit" 'ip or ip6 or arp' \
        > "$report_dir/packets.log" 2> "$report_dir/tcpdump-status.txt" &
    capture_pid=$!
    started=$SECONDS
    deadline=$((started + duration))
    while (( SECONDS < deadline )) && kill -0 "$capture_pid" 2>/dev/null; do
        {
            printf '\n=== %s ===\n' "$(date -Is)"
            run_check ss -H -ntaupe
            run_check ss -H -nw0ap
        } >> "$report_dir/socket-samples.log" 2>&1
        remaining=$((deadline - SECONDS))
        if (( remaining > 0 )); then
            sleep "$((remaining < 2 ? remaining : 2))"
        fi
    done
    elapsed=$((SECONDS - started))
    kill -TERM "$capture_pid" 2>/dev/null || true
    capture_exit=0
    wait "$capture_pid" || capture_exit=$?
    capture_pid=

    packet_count=$(awk '/^[0-9]+ packets? captured$/ {print $1}' "$report_dir/tcpdump-status.txt")
    dropped_count=$(awk '/^[0-9]+ packets? dropped by kernel$/ {print $1}' "$report_dir/tcpdump-status.txt")
    if (( capture_exit != 0 )) || [[ -z $packet_count ]]; then
        capture_status=failed
    elif (( packet_count >= packet_limit || elapsed < duration )); then
        capture_status=shortened
    elif (( ${dropped_count:-0} > 0 )); then
        capture_status=complete-with-drops
    else
        capture_status=complete
    fi

    awk '
        $4 == "Out" {
            for (field = 1; field + 3 <= NF; field++) {
                if (($field == "IP" || $field == "IP6") && $(field + 2) == ">") {
                    endpoint = $(field + 3)
                    sub(/:$/, "", endpoint)
                    count[endpoint]++
                    break
                }
            }
        }
        END {for (endpoint in count) print count[endpoint], endpoint}
    ' "$report_dir/packets.log" | sort -T "$report_dir" -k1,1nr -k2,2 > "$report_dir/outbound-destinations.txt"
fi

record_processes > "$report_dir/processes-after.txt" 2>&1
record_network > "$report_dir/network-after.txt" 2>&1
record_startup > "$report_dir/startup.txt" 2>&1
{
    run_check dpkg --verify
    run_check dpkg --audit
} > "$report_dir/package-integrity.txt" 2>&1
{
    run_check journalctl -b -k --no-pager
    run_check journalctl -b -u NetworkManager -u systemd-resolved -u ssh --no-pager
} > "$report_dir/boot-and-network-journal.txt" 2>&1
record_vendor_hashes > "$report_dir/vendor-hashes.txt" 2>&1

{
    printf 'Finished: %s\n\n' "$(date -Is)"
    printf 'Packet capture: %s\n' "$capture_status"
    if [[ -f $report_dir/tcpdump-status.txt ]]; then
        printf 'Requested seconds: %s\nElapsed seconds: %s\nPacket limit: %s\n' \
            "$duration" "$elapsed" "$packet_limit"
        cat "$report_dir/tcpdump-status.txt"
    fi
    cat <<'REPORT'

If capture ran, start with outbound-destinations.txt and use timestamps and endpoints in
packets.log and socket-samples.log to find owning processes. Outbound packets
include local traffic and replies, including replies from this SSH session.
Packet capture covers the current network namespace. Socket polling can miss
short connections. tcpdump-status.txt records capture drops and errors.

Review package ownership and hashes in processes-before.txt and
processes-after.txt. Kernel threads lack a userspace executable. Unowned
executables can include this image's locally installed software. For an
interpreter, use its PID to inspect the script or command it is running.

Review startup.txt, network-before.txt, network-after.txt and check-errors.tsv
for enabled services, timers, listeners, modules and unavailable checks. The
package integrity check compares files with the local dpkg database. Local
configuration changes can appear there. vendor-hashes.txt records SHA-256
digests for the board's installed peripheral payloads so they can be checked
against a trusted build inventory separately.

This is on-board evidence for the period observed. Use a gateway or access
point capture for independent evidence during boot and normal workloads.
REPORT
} >> "$report_dir/REPORT.txt"

printf 'Capture status: %s\nStart with: sudo less %q\n' "$capture_status" "$report_dir/REPORT.txt"
[[ $capture_status == complete ]]
