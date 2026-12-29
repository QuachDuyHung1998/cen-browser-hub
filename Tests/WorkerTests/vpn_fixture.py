#!/usr/bin/python3
"""Simulate OvpnLane's status stream and SOCKS handshake with a loopback-only TLS origin."""
import argparse
import socketserver
import ssl
import sys
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--config", type=Path, required=True)
parser.add_argument("--dns", action="append", default=[])
args, _ = parser.parse_known_args()
mode = args.config.read_text()
with Path("vpn-attempts").open("a") as attempts:
    print(",".join(args.dns) or "auto", file=attempts)
if mode == "auth":
    print("OpenVPN event event=AUTH_FAILED", file=sys.stderr)
    sys.exit(1)
dns = args.dns or ([] if mode in ("missing", "ipv6") else ["10.8.0.1"])
if mode == "incompatible":
    dns = []
ips = "ipv4=None ipv6=Some(fd00::2)" if mode == "ipv6" else "ipv4=Some(10.8.0.2) ipv6=None"
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain("cert.pem", "key.pem")


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        s = self.request
        s.settimeout(4)
        with s.makefile("rb", buffering=0) as stream:
            if stream.read(3) != b"\x05\x01\x00":
                return
            s.sendall(b"\x05\x00")
            if stream.read(4) != b"\x05\x01\x00\x03":
                return
            name = stream.read(int.from_bytes(stream.read(1), "big"))
            if stream.read(2) != b"\x01\xbb":
                return
        code = 4 if mode == "unreachable" or not dns else 5 if mode == "refused" else 0
        s.sendall(bytes([5, code, 0, 1, 0, 0, 0, 0, 0, 0]))
        if code or name != b"ipwho.is":
            return
        with ctx.wrap_socket(s, server_side=True) as tls:
            with tls.makefile("rb") as http:
                while http.readline().strip():
                    pass
            body = b'{"ip":"192.0.2.18"}'
            tls.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n"
                        b"Content-Length: %d\r\n\r\n" % len(body) + body)


with socketserver.ThreadingTCPServer(("127.0.0.1", 0), Handler) as server:
    print("SOCKS5 listening; connections require VPN readiness address=127.0.0.1:%d" % server.server_address[1], file=sys.stderr)
    print("VPN packet tunnel ready %s dns=[%s] mtu=1500" % (ips, ", ".join(dns)), file=sys.stderr)
    print("OpenVPN event event=CONNECTED", file=sys.stderr, flush=True)
    server.serve_forever()
