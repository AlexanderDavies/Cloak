#!/usr/bin/env python3
"""Fail when a compose file publishes a port with any host_ip other than 127.0.0.1 (a port with no host port is
published on a random port on every interface) or puts a service on the host network, so a local stack is never
reachable from the network (keel-otel:telemetry, keel-kafka:producers-and-consumers, keel-keycloak:realm).

Usage: scripts/check-loopback-ports.py <compose-file>...
"""
import json
import subprocess
import sys


def exposed(compose_file):
    """The services' exposures in compose_file, as `service:port` strings (empty when every port is loopback)."""
    config = json.loads(subprocess.run(["docker", "compose", "-f", compose_file, "config", "--format", "json"],
                                       check=True, capture_output=True, text=True).stdout)
    bad = []
    for service, spec in config["services"].items():
        if spec.get("network_mode") == "host":
            bad.append(f"{service}:host-network")
        for port in spec.get("ports", []):
            if port.get("host_ip") != "127.0.0.1":
                bad.append(f"{service}:{port.get('published') or 'random->' + str(port.get('target'))}")
    return bad


def main(files):
    if not files:
        print("usage: check-loopback-ports.py <compose-file>...", file=sys.stderr)
        return 2
    status = 0
    for compose_file in files:
        try:
            bad = exposed(compose_file)
        except subprocess.CalledProcessError as error:
            print(f"{compose_file}: docker compose config failed: {error.stderr.strip()}")
            status = 1
            continue
        if bad:
            print(f"{compose_file}: not bound to 127.0.0.1: {', '.join(bad)}")
            status = 1
        else:
            print(f"{compose_file}: all ports on 127.0.0.1")
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
