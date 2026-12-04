#!/usr/bin/env python3
from __future__ import annotations

import asyncio
import socket
import unittest
from unittest.mock import patch

import httpx

from apps.tool_gateway.app.main import _external_get
from apps.tool_gateway.app import security
from apps.tool_gateway.app.security import (
    DestinationResolutionTimeout,
    PublicDestinationTransport,
    UnsafeUrlError,
    resolve_public_addresses,
    validate_url_syntax,
)


class _BodyStream(httpx.AsyncByteStream):
    async def __aiter__(self):
        yield b"ok"

    async def aclose(self) -> None:
        return None


class _RecordingTransport(httpx.AsyncBaseTransport):
    def __init__(self, fail_first: bool = False, fail_all: bool = False) -> None:
        self.requests: list[httpx.Request] = []
        self.fail_first = fail_first
        self.fail_all = fail_all

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        if self.fail_all or (self.fail_first and len(self.requests) == 1):
            raise httpx.ConnectError("synthetic connect failure", request=request)
        return httpx.Response(200, stream=_BodyStream(), request=request)

    async def aclose(self) -> None:
        return None


class _RedirectingTransport(_RecordingTransport):
    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        if request.headers["host"] == "start.example":
            return httpx.Response(
                302,
                headers={"location": "https://target.example/final"},
                stream=_BodyStream(),
                request=request,
            )
        return httpx.Response(200, stream=_BodyStream(), request=request)


class ToolGatewaySsrfTests(unittest.TestCase):
    def test_rejects_credentials_and_non_http_schemes(self) -> None:
        for url in ("file:///etc/passwd", "http://user:pass@example.com/"):
            with self.assertRaises(UnsafeUrlError):
                validate_url_syntax(url)

    def test_rejects_nonstandard_ports(self) -> None:
        with self.assertRaises(UnsafeUrlError):
            validate_url_syntax("https://example.com:8443/file")

    def test_rejects_private_and_loopback_dns_answers(self) -> None:
        answers = [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", 0)),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("10.0.0.4", 0)),
        ]
        with patch("socket.getaddrinfo", return_value=answers):
            with self.assertRaises(UnsafeUrlError):
                resolve_public_addresses("attacker.example")

    def test_accepts_only_global_dns_answers(self) -> None:
        answers = [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 0))]
        with patch("socket.getaddrinfo", return_value=answers):
            self.assertEqual(resolve_public_addresses("example.com"), {"93.184.216.34"})

    def test_hostname_resolution_has_a_bounded_wait(self) -> None:
        async def slow_resolve(*args, **kwargs):
            await asyncio.sleep(0.05)

        async def run() -> None:
            await security.resolve_public_addresses_bounded("example.com")

        with patch.object(security, "DNS_RESOLUTION_TIMEOUT_SECONDS", 0.001):
            with patch.object(security.asyncio, "to_thread", side_effect=slow_resolve):
                with self.assertRaises(DestinationResolutionTimeout):
                    asyncio.run(run())

    def test_pins_connection_and_preserves_http_host_and_tls_name(self) -> None:
        answers = [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 0)),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("1.1.1.1", 0)),
        ]
        inner = _RecordingTransport()

        async def run() -> httpx.Response:
            async with httpx.AsyncClient(
                transport=PublicDestinationTransport(inner), trust_env=False
            ) as client:
                return await client.get("https://example.com/resource")

        with patch("socket.getaddrinfo", return_value=answers):
            response = asyncio.run(run())
        self.assertIn(inner.requests[0].url.host, {"1.1.1.1", "93.184.216.34"})
        self.assertEqual(inner.requests[0].headers["host"], "example.com")
        self.assertEqual(inner.requests[0].headers["connection"], "close")
        self.assertEqual(inner.requests[0].extensions["sni_hostname"], "example.com")
        self.assertEqual(response.url.host, "example.com")

    def test_falls_back_only_to_another_validated_public_address(self) -> None:
        answers = [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 0)),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("1.1.1.1", 0)),
        ]
        inner = _RecordingTransport(fail_first=True)

        async def run() -> httpx.Response:
            async with httpx.AsyncClient(
                transport=PublicDestinationTransport(inner), trust_env=False
            ) as client:
                return await client.get("http://example.com/resource")

        with patch("socket.getaddrinfo", return_value=answers):
            response = asyncio.run(run())
        self.assertEqual([request.url.host for request in inner.requests], ["1.1.1.1", "93.184.216.34"])
        self.assertEqual(response.url.host, "example.com")

    def test_rejects_mixed_public_and_private_answers_before_connecting(self) -> None:
        answers = [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 0)),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", 0)),
        ]
        inner = _RecordingTransport()

        async def run() -> None:
            async with httpx.AsyncClient(
                transport=PublicDestinationTransport(inner), trust_env=False
            ) as client:
                await client.get("http://example.com/resource")

        with patch("socket.getaddrinfo", return_value=answers):
            with self.assertRaises(UnsafeUrlError):
                asyncio.run(run())
        self.assertEqual(inner.requests, [])

    def test_propagates_connect_error_after_all_public_addresses_fail(self) -> None:
        answers = [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 0)),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("1.1.1.1", 0)),
        ]
        inner = _RecordingTransport(fail_all=True)

        async def run() -> None:
            async with httpx.AsyncClient(
                transport=PublicDestinationTransport(inner), trust_env=False
            ) as client:
                await client.get("http://example.com/resource")

        with patch("socket.getaddrinfo", return_value=answers):
            with self.assertRaises(httpx.ConnectError):
                asyncio.run(run())
        self.assertEqual(len(inner.requests), 2)

    def test_redirect_is_revalidated_and_pinned_separately(self) -> None:
        dns_hosts: list[str] = []
        answer = [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 0))]

        def resolve(hostname: str, *args, **kwargs):
            dns_hosts.append(hostname)
            return answer

        inner = _RedirectingTransport()

        async def run() -> tuple[httpx.Response, bytes, bool]:
            async with httpx.AsyncClient(
                transport=PublicDestinationTransport(inner), trust_env=False
            ) as client:
                return await _external_get(
                    client,
                    "https://start.example/first",
                    max_bytes=1024,
                    accept="text/html",
                )

        with patch("socket.getaddrinfo", side_effect=resolve):
            response, raw, truncated = asyncio.run(run())
        self.assertEqual(dns_hosts, ["start.example", "target.example"])
        self.assertEqual([request.headers["host"] for request in inner.requests], ["start.example", "target.example"])
        self.assertEqual([request.url.host for request in inner.requests], ["93.184.216.34", "93.184.216.34"])
        self.assertEqual(response.url.host, "target.example")
        self.assertEqual(raw, b"ok")
        self.assertFalse(truncated)


if __name__ == "__main__":
    unittest.main()
