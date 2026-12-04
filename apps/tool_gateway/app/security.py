from __future__ import annotations

import asyncio
import ipaddress
import socket
from urllib.parse import urlsplit

import httpx


class UnsafeUrlError(ValueError):
    pass


class DestinationResolutionTimeout(TimeoutError):
    pass


DNS_RESOLUTION_TIMEOUT_SECONDS = 5.0


def _validate_ip(value: str) -> None:
    ip = ipaddress.ip_address(value)
    if not ip.is_global or ip.is_multicast or ip.is_reserved:
        raise UnsafeUrlError("destination address is not public")


def validate_url_syntax(url: str) -> str:
    try:
        parsed = urlsplit(url)
        port = parsed.port
    except ValueError as exc:
        raise UnsafeUrlError("URL is malformed") from exc
    if parsed.scheme not in {"http", "https"}:
        raise UnsafeUrlError("only http and https URLs are allowed")
    if parsed.username or parsed.password:
        raise UnsafeUrlError("URL credentials are not allowed")
    if not parsed.hostname:
        raise UnsafeUrlError("URL hostname is required")
    if port is not None and port not in {80, 443}:
        raise UnsafeUrlError("only standard HTTP ports are allowed")
    return parsed.hostname


def resolve_public_addresses(hostname: str) -> set[str]:
    try:
        records = socket.getaddrinfo(hostname, None, type=socket.SOCK_STREAM)
    except socket.gaierror as exc:
        raise UnsafeUrlError(f"hostname cannot be resolved: {hostname}") from exc
    addresses = {record[4][0] for record in records}
    if not addresses:
        raise UnsafeUrlError(f"hostname has no addresses: {hostname}")
    for address in addresses:
        _validate_ip(address)
    return addresses


async def resolve_public_addresses_bounded(hostname: str) -> set[str]:
    try:
        ip = ipaddress.ip_address(hostname)
    except ValueError:
        try:
            return await asyncio.wait_for(
                asyncio.to_thread(resolve_public_addresses, hostname),
                timeout=DNS_RESOLUTION_TIMEOUT_SECONDS,
            )
        except TimeoutError as exc:
            raise DestinationResolutionTimeout("hostname resolution timed out") from exc
    _validate_ip(str(ip))
    return {str(ip)}


class PublicDestinationTransport(httpx.AsyncBaseTransport):
    """Connect to a validated IP and verify TLS for the original hostname."""

    def __init__(self, transport: httpx.AsyncBaseTransport | None = None) -> None:
        # The pool uses the pinned IP as origin, so each request must open a
        # fresh connection and verify the certificate for its own hostname.
        self._transport = transport or httpx.AsyncHTTPTransport(
            http1=True,
            http2=False,
            limits=httpx.Limits(max_keepalive_connections=0),
        )

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        hostname = request.url.raw_host.decode("ascii")
        addresses = await resolve_public_addresses_bounded(hostname)
        extensions = dict(request.extensions)
        if request.url.scheme == "https":
            extensions["sni_hostname"] = hostname
        headers = request.headers.copy()
        headers["Connection"] = "close"
        last_error: httpx.ConnectError | httpx.ConnectTimeout | None = None
        for address in sorted(addresses):
            pinned_request = httpx.Request(
                method=request.method,
                url=request.url.copy_with(host=address),
                headers=headers,
                stream=request.stream,
                extensions=extensions,
            )
            try:
                response = await self._transport.handle_async_request(pinned_request)
            except (httpx.ConnectError, httpx.ConnectTimeout) as exc:
                last_error = exc
                continue
            return httpx.Response(
                status_code=response.status_code,
                headers=response.headers,
                stream=response.stream,
                extensions=response.extensions,
                request=request,
            )

        if last_error is not None:
            raise last_error
        raise UnsafeUrlError("hostname has no public addresses")

    async def aclose(self) -> None:
        await self._transport.aclose()
