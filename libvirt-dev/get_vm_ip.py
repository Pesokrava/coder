#!/usr/bin/env python3
"""
Resolve a libvirt VM's IPv4 address via the kernel neighbour table (netlink).
Used as a Terraform external data source — reads {"vm_name": "..."} from stdin,
outputs {"ip": "<addr>"} to stdout.
"""

import json
import socket
import subprocess
import sys
import time

from pyroute2 import IPRoute


def get_mac(vm_name):
    out = subprocess.check_output(
        ["virsh", "--connect", "qemu:///system", "domiflist", vm_name],
        stderr=subprocess.DEVNULL,
        text=True,
    )
    for line in out.splitlines():
        parts = line.split()
        if "bridge" in parts:
            return parts[-1].lower()
    return ""


def get_ip_from_neigh(ipr, ifindex, mac):
    neighbours = ipr.get_neighbours(ifindex=ifindex, family=socket.AF_INET)
    for n in neighbours:
        n_mac = n.get_attr("NDA_LLADDR")
        n_ip = n.get_attr("NDA_DST")
        state = n["state"]
        # NUD states: reachable=2, stale=4, delay=8, probe=16
        if n_mac and n_mac.lower() == mac and state in (2, 4, 8, 16):
            return n_ip
    return ""


def main():
    query = json.load(sys.stdin)
    vm_name = query["vm_name"]

    mac = get_mac(vm_name)
    if not mac:
        sys.exit(1)

    ip = ""
    with IPRoute() as ipr:
        links = ipr.get_links(ifname="br0")
        if not links:
            sys.exit(1)
        ifindex = links[0]["index"]

        for _ in range(60):  # up to 5 minutes
            ip = get_ip_from_neigh(ipr, ifindex, mac)
            if ip:
                break
            time.sleep(5)

    if not ip:
        sys.exit(1)

    print(json.dumps({"ip": ip}))
    sys.exit(0)


if __name__ == "__main__":
    main()
