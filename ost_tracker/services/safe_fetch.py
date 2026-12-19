"""Fetch a user-supplied URL without letting it reach this machine or the LAN.

Every hop (including redirects) must be http(s) to a host whose addresses are
all public, and the connection is made to one of the checked addresses so a
second DNS answer cannot swap in a private one. The ``Host`` header and TLS
server name stay those of the URL.
"""

from __future__ import annotations

import ipaddress
import socket
from typing import Mapping

import httpx

_MAX_REDIRECTS = 5
_DEFAULT_PORTS = {"http": 80, "https": 443}
_NAT64 = ipaddress.ip_network("64:ff9b::/96")


def _resolve_addresses(host: str, port: int) -> list[str]:
    found = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    return list(dict.fromkeys(entry[4][0] for entry in found))


def _is_public(address: str) -> bool:
    ip = ipaddress.ip_address(address.split("%")[0])
    if ip.version == 6:
        embedded = ip.ipv4_mapped or ip.sixtofour
        if embedded is None and ip in _NAT64:
            embedded = ipaddress.ip_address(int(ip) & 0xFFFFFFFF)
        ip = embedded or ip
    return ip.is_global and not ip.is_multicast


def _public_addresses(url: httpx.URL) -> list[str]:
    if url.scheme not in _DEFAULT_PORTS or not url.host:
        raise ValueError("Only http and https URLs are allowed")
    host = url.raw_host.decode("ascii")
    addresses = _resolve_addresses(host, url.port or _DEFAULT_PORTS[url.scheme])
    if not addresses or not all(_is_public(address) for address in addresses):
        raise ValueError("That address is not on the public internet")
    return addresses


def _send_pinned(
    client: httpx.Client, url: httpx.URL, addresses: list[str], headers: Mapping[str, str]
) -> httpx.Response:
    failure = None
    for address in addresses:
        request = client.build_request(
            "GET",
            url.copy_with(host=address),
            headers={**headers, "Host": url.netloc.decode("ascii")},
            extensions={"sni_hostname": url.raw_host.decode("ascii")},
        )
        try:
            return client.send(request, stream=True, follow_redirects=False)
        except httpx.ConnectError as exc:
            failure = exc
    raise failure


def _read_capped(response: httpx.Response, max_bytes: int) -> bytes:
    body = bytearray()
    for chunk in response.iter_bytes():
        body.extend(chunk)
        if len(body) > max_bytes:
            raise ValueError("That file is too large")
    return bytes(body)


def fetch_public_bytes(
    client: httpx.Client, url: str, *, headers: Mapping[str, str], max_bytes: int
) -> bytes:
    """Body of ``url``. Raises ValueError, OSError or an httpx error."""
    current = httpx.URL(url)
    for _ in range(_MAX_REDIRECTS + 1):
        response = _send_pinned(client, current, _public_addresses(current), headers)
        try:
            if response.has_redirect_location:
                current = current.join(response.headers["location"])
                continue
            response.raise_for_status()
            return _read_capped(response, max_bytes)
        finally:
            response.close()
    raise ValueError("Too many redirects")
