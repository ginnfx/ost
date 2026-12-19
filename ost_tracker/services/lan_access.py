"""What a device on the local network may do in LAN mode.

The pairing code is long-lived and travels over plain HTTP, so it is not given
the run of the library: the iPhone companion only reads and controls playback.
The Mac's own app connects over loopback and is unrestricted.
"""

from __future__ import annotations

import ipaddress
import re
from typing import Optional

_REMOTE_ROUTES = (
    ("GET", r"/health"),
    ("GET", r"/sync/state"),
    ("GET", r"/covers/-?\d+"),
    ("POST", r"/player/(play|pause|seek|stop)"),
)


def is_loopback(host: Optional[str]) -> bool:
    try:
        address = ipaddress.ip_address(host or "")
    except ValueError:
        return False
    return (getattr(address, "ipv4_mapped", None) or address).is_loopback


def remote_may(method: str, path: str) -> bool:
    return any(method == verb and re.fullmatch(pattern, path) for verb, pattern in _REMOTE_ROUTES)
