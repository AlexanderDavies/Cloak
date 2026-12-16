#!/usr/bin/env python3
"""Fail when a compose file publishes a port on any interface but 127.0.0.1, so a local stack is never reachable
from the network (keel-otel:telemetry, keel-kafka:producers-and-consumers, keel-keycloak:realm).

Usage: scripts/check-loopback-ports.py <compose-file>...
"""
import json
import subprocess
import sys


def exposed(compose_file):
    config = json.loads(subprocess.run(["docker", "compose", "-f", compose_file, "config", "--format", "json"],
                                       check=True, capture_output=True, text=True).stdout)
    return [f"{service}:{port['published']}"
            for service, spec in config["services"].items()
            for port in spec.get("ports", [])
            if port.get("published") and port.get("host_ip") != "127.0.0.1"]


def main(files):
    status = 0
    for compose_file in files:
        bad = exposed(compose_file)
        if bad:
            print(f"{compose_file}: ports not bound to 127.0.0.1: {', '.join(bad)}")
            status = 1
        else:
            print(f"{compose_file}: all ports on 127.0.0.1")
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
