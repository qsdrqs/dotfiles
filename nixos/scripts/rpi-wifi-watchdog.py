#!/usr/bin/env python3
'''
Copyright (C) 2026 qsdrqs

Author: qsdrqs <qsdrqs@gmail.com>
All Right Reserved

Recover an rtw88 AP after terminal USB errors or client connectivity failures.
Usage: rpi-wifi-watchdog.py <ap_interface> <probe_interface>
'''

import json
import os
import re
import socket
import subprocess
import sys
import time
from ipaddress import IPv4Interface
from pathlib import Path

MIN_RELOAD_INTERVAL = 60  # seconds
CHECK_INTERVAL = 30  # seconds
PROBE_FAILURE_THRESHOLD = 3
COMMAND_TIMEOUT = 5  # seconds
RECONNECT_TIMEOUT = 90  # seconds, including AP startup and DHCP
ASSOCIATION_CHECK_INTERVAL = 600  # seconds between probe-only challenges
DRIVER_FAULT = (
    r"^rtw88_8822bu .*: (USB TX ep 0x[[:xdigit:]]+ (recovery failed:|clear-halt failed:)"
    r"|failed to get tx report)"
)
CHECK_ERRORS = (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError)


def log(msg):
    print(f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] {msg}", flush=True)


def command(*argv, timeout=COMMAND_TIMEOUT):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise OSError(f"{argv[0]} exit {result.returncode}: {(result.stderr or result.stdout).strip()}")
    return result.stdout.strip()


def journal_entry(*matches, pattern, since=None):
    args = ["journalctl", "-q", "-b", "--no-pager", "-n", "1", "-o", "json",
            "--output-fields=MESSAGE", "--grep", pattern, *matches]
    if since is not None:
        args.extend(["--since", f"@{int(since)}"])
    result = subprocess.run(args, capture_output=True, text=True, timeout=15)
    if result.returncode == 1 and not (result.stdout or result.stderr):
        return None
    if result.returncode or result.stderr:
        raise OSError(f"journalctl exit {result.returncode}: {result.stderr.strip()}")
    return json.loads(result.stdout) if result.stdout.strip() else None


def ap_started():
    return int(command("systemctl", "show", "hostapd", "-P", "ExecMainStartTimestampMonotonic"))


def driver_fault(device, since=None):
    if device is None:
        return None
    return journal_entry("-k", f"_KERNEL_DEVICE=+usb:{device.name}", pattern=DRIVER_FAULT, since=since)


def usb_interface(interface):
    device = Path("/sys/class/net", interface, "device")
    if (device / "driver").resolve().name == "rtw88_8822bu":
        return device.resolve(strict=True)
    return None


def reset_adapter(device):
    if device is None:
        raise OSError("No known USB port for the AP")
    usb = device.parent
    if ((usb / "idVendor").read_text().strip(), (usb / "idProduct").read_text().strip()) != ("0bda", "b812"):
        raise OSError(f"Expected RTL8822BU at {usb.name}")
    address = "/".join(f"{int((usb / key).read_text()):03}" for key in ("busnum", "devnum"))
    log(f"Resetting RTL8822BU on port {usb.name}, USB address {address}")
    response = command("usbreset", address, timeout=20)
    # usbutils also exits zero when USBDEVFS_RESET fails.
    if not response.endswith("... ok"):
        raise OSError(response)


def video_queue_works(ap, probe):
    # mac80211 priorities 256..263 explicitly select TID 0..7. TID 5
    # exercises the RTL8822BU video OUT endpoint, unlike ordinary ARP.
    protocol = 0x88B5  # Local experimental EtherType
    dest = bytes.fromhex(Path("/sys/class/net", probe, "address").read_text().strip().replace(":", ""))
    payload = os.urandom(80)
    with socket.socket(socket.AF_PACKET, socket.SOCK_DGRAM, socket.htons(protocol)) as rx, \
            socket.socket(socket.AF_PACKET, socket.SOCK_DGRAM, socket.htons(protocol)) as tx:
        rx.bind((probe, protocol))
        tx.setsockopt(socket.SOL_SOCKET, socket.SO_PRIORITY, 256 + 5)
        for _ in range(3):
            tx.sendto(payload, (ap, protocol, 0, 0, dest))
            deadline = time.monotonic() + 1
            while (remaining := deadline - time.monotonic()) > 0:
                rx.settimeout(remaining)
                try:
                    if rx.recv(2048) == payload:
                        return True
                except TimeoutError:
                    break
    return False


def probe_interfaces(wifi_interface, probe_interface):
    result = subprocess.run(
        ["ip", "-j", "address", "show"],
        capture_output=True, text=True, check=True, timeout=COMMAND_TIMEOUT
    )
    addresses = json.loads(result.stdout)
    if not addresses:
        raise ValueError("ip returned no interface data")
    interfaces = {item["ifname"]: item for item in addresses}
    if probe_interface not in interfaces:
        raise ValueError(f"Probe interface {probe_interface} is missing")
    probe = interfaces[probe_interface]
    if "UP" not in probe["flags"]:
        raise ValueError(f"Probe interface {probe_interface} is administratively down")
    return interfaces.get(wifi_interface), probe


def probe_failure(wifi_interface, probe_interface):
    """Return a connectivity failure; an unavailable probe raises instead."""
    ap, probe = probe_interfaces(wifi_interface, probe_interface)
    if ap is None:
        return f"AP interface {wifi_interface} is missing"

    result = subprocess.run(
        ["iw", "dev", probe_interface, "link"],
        capture_output=True, text=True, check=True, timeout=COMMAND_TIMEOUT
    )
    link = result.stdout.strip()
    if link == "Not connected.":
        return f"{probe_interface} is not associated with the AP"
    if not link.startswith("Connected to "):
        raise ValueError(f"Unexpected iw link output: {link!r}")
    bssid = link.split()[2].lower()
    if bssid != ap["address"].lower():
        raise ValueError(f"{probe_interface} is associated with another AP ({bssid})")

    ap_addresses = [
        IPv4Interface(f"{addr['local']}/{addr['prefixlen']}")
        for addr in ap["addr_info"]
        if addr["family"] == "inet" and addr["scope"] == "global"
    ]
    probe_addresses = [
        IPv4Interface(f"{addr['local']}/{addr['prefixlen']}")
        for addr in probe["addr_info"]
        if addr["family"] == "inet" and addr["scope"] == "global"
    ]
    if not ap_addresses:
        return f"AP interface {wifi_interface} has no IPv4 address"
    if not probe_addresses:
        return f"{probe_interface} is associated but has no IPv4 address"
    target = next((
        ap_addr.ip
        for ap_addr in ap_addresses
        for probe_addr in probe_addresses
        if probe_addr.ip in ap_addr.network and ap_addr.ip in probe_addr.network
    ), None)
    if target is None:
        return f"{probe_interface} has no IPv4 address in the AP subnet"

    # DAD uses source 0.0.0.0; a local source IP is rejected on this same-host
    # wireless path. In DAD mode, exit 1 means a reply and exit 0 means silence.
    cmd = ["arping", "-D", "-q", "-I", probe_interface, "-c", "3", "-w", "3", str(target)]
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=COMMAND_TIMEOUT)
    if result.returncode == 1:
        if not video_queue_works(wifi_interface, probe_interface):
            return f"No video-priority frame received on {probe_interface} from {wifi_interface}"
        return None
    if result.returncode == 0:
        return f"No ARP reply from {target} through {probe_interface}"
    raise subprocess.CalledProcessError(
        result.returncode, cmd, output=result.stdout, stderr=result.stderr
    )


def client_issue(ap, probe, failures):
    failure = probe_failure(ap, probe)
    if failure is None:
        if failures:
            log(f"Client probe {probe} recovered.")
        return None, 0
    failures += 1
    log(f"Client probe failed ({failures}/{PROBE_FAILURE_THRESHOLD}): {failure}")
    return (failure if failures >= PROBE_FAILURE_THRESHOLD else None), failures


def mono_us():
    return time.monotonic_ns() // 1000


def fresh_handshake(ap, probe, after):
    mac = Path("/sys/class/net", probe, "address").read_text().strip()
    handshake = journal_entry("-u", "hostapd", pattern=(
        f"^{re.escape(ap)}: EAPOL-4WAY-HS-COMPLETED {re.escape(mac)}$"
    ))
    return handshake is not None and int(handshake["__MONOTONIC_TIMESTAMP"]) >= after


def reassociate_probe(probe):
    service = "fi.w1.wpa_supplicant1"
    reply = command("busctl", "--json=short", "call", service, "/fi/w1/wpa_supplicant1",
                    service, "GetInterface", "s", probe)
    obj = json.loads(reply)["data"][0]
    command("busctl", "call", service, obj, f"{service}.Interface", "Reassociate")
    log(f"Requested a fresh association on probe {probe}.")


def verify_recovery(ap, probe, device, after):
    deadline = time.monotonic() + RECONNECT_TIMEOUT
    requested = False
    failure = "No verification result"
    observable = False
    while time.monotonic() < deadline:
        try:
            cutoff = max(ap_started(), after)
            fault = driver_fault(device)
            if fault and int(fault["__MONOTONIC_TIMESTAMP"]) >= cutoff:
                log(f"Fault during recovery: {fault['MESSAGE']}")
                return False
            if fresh_handshake(ap, probe, cutoff):
                failure = probe_failure(ap, probe)
                if failure is None:
                    log(f"Verified fresh WPA handshake, ARP and video-priority delivery through {probe} on {ap}.")
                    return True
            else:
                failure = f"No fresh WPA handshake from {probe}"
                probe_interfaces(ap, probe)
                if not requested:
                    enabled = journal_entry("-u", "hostapd", pattern=f"^{re.escape(ap)}: AP-ENABLED$")
                    if enabled and int(enabled["__MONOTONIC_TIMESTAMP"]) >= cutoff:
                        reassociate_probe(probe)
                        requested = True
            observable = True
        except CHECK_ERRORS as error:
            failure = str(error)
            observable = False
        time.sleep(3)
    log(f"Client verification timed out: {failure}")
    return False if observable else None


def capture_incident(ap, probe, device):
    commands = [
        ("ip", "-br", "link", "show", "dev", ap),
        ("iw", "dev", probe, "link"),
        ("journalctl", "-q", "-b", "-u", "hostapd", "-n", "8", "--no-pager",
         "--grep", "did not acknowledge authentication response|EAPOL-4WAY-HS-COMPLETED|AP-DISABLED"),
    ]
    if device:
        commands.append(("journalctl", "-q", "-b", "-k", f"_KERNEL_DEVICE=+usb:{device.name}",
                         "-n", "10", "--no-pager", "--grep", "USB TX ep|failed to get tx report"))
    for args in commands:
        try:
            log(command(*args) or "No matching entries")
        except CHECK_ERRORS as error:
            log(f"Could not capture {args[0]}: {error}")


def recover(ap, probe, device, reset_marker):
    capture_incident(ap, probe, device)
    after = mono_us()
    try:
        if device is None:
            command("modprobe", "rtw88_8822bu", timeout=20)
        log(f"Restarting hostapd on {ap}")
        command("systemctl", "restart", "--no-block", "hostapd")
        if verify_recovery(ap, probe, device, after) is not False:
            return
    except CHECK_ERRORS as error:
        log(f"AP restart failed: {error}")

    # /run survives service restarts but not reboots. Mark the attempt before
    # touching USB; a missing probe must not put the radio in a reset loop.
    after = mono_us()
    temp = reset_marker.with_suffix(".tmp")
    temp.write_text(str(after))
    temp.replace(reset_marker)
    try:
        device = usb_interface(ap) or device
        command("systemctl", "stop", "hostapd", timeout=30)
        reset_adapter(device)
    except CHECK_ERRORS as error:
        log(f"USB recovery failed: {error}")
    finally:
        command("systemctl", "start", "--no-block", "hostapd")

    if verify_recovery(ap, probe, device, after):
        reset_marker.unlink()
    else:
        log("Recovery unverified; leaving hostapd started and suppressing further resets until a verified reconnection.")


def monitor(ap, probe):
    reset_marker = Path(f"/run/wifi-watchdog-{ap}.reset")
    if reset_marker.exists():
        # A previous invocation may have stopped between USB reset and AP start.
        command("systemctl", "start", "--no-block", "hostapd")
    device = None
    failures = 0
    next_recovery = 0
    next_challenge = 0
    pending = None
    since = None
    while True:
        tick = time.monotonic()
        try:
            current = usb_interface(ap)
            if current is not None and current != device:
                device = current
                since = pending = None
            # Replay this boot on startup and keep faults across cooldowns.
            before_query = time.time()
            if since is not None and since > before_query:
                since = None
            auth_since = since if since is not None else before_query - CHECK_INTERVAL
            try:
                latest = driver_fault(device, since)
                if device is not None:
                    since = before_query - 1
                if latest:
                    pending = latest
            except CHECK_ERRORS as error:
                log(f"Error checking kernel journal: {error}")
            started = ap_started()
            reason = None
            if pending and int(pending["__MONOTONIC_TIMESTAMP"]) < started:
                # A service restart alone does not prove new clients can join.
                if not reset_marker.exists():
                    verified = verify_recovery(ap, probe, device, started)
                    if verified is None:
                        raise OSError("Cannot verify the previous AP restart; retaining the fault")
                    if verified is False:
                        reason = "Client could not reconnect after the previous AP restart"
                if not reason:
                    pending = None

            if reset_marker.exists():
                after = int(reset_marker.read_text())
                if pending:
                    after = max(after, int(pending["__MONOTONIC_TIMESTAMP"]))
                if fresh_handshake(ap, probe, max(after, started)) and probe_failure(ap, probe) is None:
                    reset_marker.unlink()
                    pending = None
                    failures = 0
                    log(f"Verified reconnection through {probe}; recovery rearmed.")
            elif pending:
                reason = reason or pending["MESSAGE"]
            else:
                reason, failures = client_issue(ap, probe, failures)
                if not failures and tick >= next_challenge:
                    missed = journal_entry("-u", "hostapd", since=auth_since, pattern=(
                        f"^{re.escape(ap)}: STA .* did not acknowledge authentication response$"
                    ))
                    if missed and int(missed["__MONOTONIC_TIMESTAMP"]) >= started:
                        next_challenge = tick + ASSOCIATION_CHECK_INTERVAL
                        log(f"Checking new associations after: {missed['MESSAGE']}")
                        after = mono_us()
                        reassociate_probe(probe)
                        if verify_recovery(ap, probe, device, after) is False:
                            reason = f"{probe} could not reconnect after an unacknowledged authentication"
            if reason and tick >= next_recovery and not reset_marker.exists():
                log(f"AP recovery triggered: {reason}")
                recover(ap, probe, device, reset_marker)
                failures = 0
                next_recovery = time.monotonic() + MIN_RELOAD_INTERVAL
        except CHECK_ERRORS as error:
            failures = 0
            log(f"Error checking AP: {error}")
        time.sleep(max(0, CHECK_INTERVAL - (time.monotonic() - tick)))

def main():
    # check root
    if not os.geteuid() == 0:
        sys.exit('Script must be run as root')

    if len(sys.argv) != 3:
        sys.exit("Usage: python3 rpi-wifi-watchdog.py <ap_interface> <probe_interface>")
    else:
        wifi_interface, probe_interface = sys.argv[1:]
    if wifi_interface == probe_interface:
        sys.exit("AP and probe interfaces must be different")

    log(f"Starting WiFi Watchdog for {wifi_interface}...")
    log(f"Monitoring driver faults and connectivity through {probe_interface}.")
    monitor(wifi_interface, probe_interface)

if __name__ == '__main__':
    main()
