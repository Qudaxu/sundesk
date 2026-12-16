"""Run the native Windows transfer test against an ephemeral Swift host.

The SSH channel carries only the test configuration and results. File bytes
travel over the pinned TLS connection initiated by the Windows client.
"""
import ipaddress
import json
import os
import re
import subprocess
import sys

alias = os.environ["SUNDECK_TEST_SSH"]
checkout = os.environ["SUNDECK_TEST_WIN_DIR"]
if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", alias):
    sys.exit("Expected an SSH host alias")
if not re.fullmatch(r"[A-Za-z]:(?:\\[A-Za-z0-9_. -]+)+", checkout):
    sys.exit("Expected an absolute Windows checkout path")

config = json.load(sys.stdin)
config["host"] = str(ipaddress.IPv4Address(os.environ["SUNDECK_TEST_MAC_IP"]))
command = (
    rf'cd /d "{checkout}\apps\win-companion\build" && '
    'set SUNDECK_TEST_LAN=1&& sundeck_win_tests.exe "[.lan]"'
)
result = subprocess.run(
    ["ssh", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", alias, command],
    input=json.dumps(config).encode(), timeout=1200,
)
sys.exit(result.returncode)
