"""Optional end-to-end test. Run sh scripts/test.sh first and start Docker Desktop."""
import base64
import hashlib
import http.server
import json
from pathlib import Path
import shutil
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import uuid


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def prepare(root):
    def openssl(*args, **kwargs):
        return run("openssl", *args, cwd=root, stderr=subprocess.DEVNULL, **kwargs)

    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj",
            "/CN=Cen Browser Hub test CA", "-keyout", "ca.key", "-out", "ca.crt")
    for name, usage in [("server", "serverAuth"), ("client", "clientAuth")]:
        openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=" + name,
                "-keyout", name + ".key", "-out", name + ".csr")
        (root / "extensions").write_text("basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=" + usage)
        openssl("x509", "-req", "-days", "1", "-in", name + ".csr", "-CA", "ca.crt", "-CAkey",
                "ca.key", "-set_serial", "1" if name == "server" else "2",
                "-extfile", "extensions", "-out", name + ".crt")
    (root / "server.conf").write_text("""dev tun
proto tcp-server
port 1194
topology subnet
server 10.66.0.0 255.255.255.0
push "dhcp-option DNS 10.66.0.1"
push "redirect-gateway def1"
ca ca.crt
cert server.crt
key server.key
dh none
keepalive 10 60
script-security 2
auth-user-pass-verify "/bin/sh /fixture/check-auth" via-file
verb 3
""")
    (root / "check-auth").write_text("""{ IFS= read -r user; IFS= read -r pass; } < "$1"
[ "$user" = fixture-user ] && [ "$pass" = 'fixture-pass!42' ]
""")
    pub = openssl("x509", "-in", "server.crt", "-pubkey", "-noout", stdout=subprocess.PIPE).stdout
    der = openssl("pkey", "-pubin", "-outform", "DER", input=pub, stdout=subprocess.PIPE).stdout
    return base64.b64encode(hashlib.sha256(der).digest()).decode()


def check(root, container, spki):
    address = run("docker", "port", container, "1194/tcp", capture_output=True, text=True).stdout.strip()
    host, port = address.rsplit(":", 1)
    assert host == "127.0.0.1"
    config = f"client\ndev tun\nproto tcp-client\nremote 127.0.0.1 {int(port)}\nremote-cert-tls server\nauth-user-pass\n"
    for tag, filename in [("ca", "ca.crt"), ("cert", "client.crt"), ("key", "client.key")]:
        config += f"<{tag}>\n{(root / filename).read_text().strip()}\n</{tag}>\n"
    profile = root / "local client.ovpn"
    profile.write_text(config)
    with subprocess.Popen([".build/debug/CenBrowserHubChecks", "--openvpn-fixture", str(profile), spki]) as client:
        try:
            deadline = time.monotonic() + 90
            while not (root / "disconnect").exists() and client.poll() is None:
                if time.monotonic() > deadline:
                    raise RuntimeError("Timed out before disconnect test")
                time.sleep(.1)
            if client.poll() is None:
                run("docker", "exec", container, "pkill", "-TERM", "-x", "openvpn")
            if client.wait(timeout=60) != 0:
                raise RuntimeError("OpenVPN integration failed")
        finally:
            if client.poll() is None:
                client.kill()


class Origin(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("Host", "").split(":")[0] == "web.cen.invalid":
            body = ("vpn-peer " + self.client_address[0] + " " + self.path).encode()
            kind = "text/plain"
        else:
            body = json.dumps({"ip": "192.0.2.18", "country": "JP", "timezone": "Asia/Tokyo"}).encode()
            kind = "application/json"
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def serve():
    plain = http.server.ThreadingHTTPServer(("", 80), Origin)
    threading.Thread(target=plain.serve_forever, daemon=True).start()
    secure = http.server.ThreadingHTTPServer(("", 443), Origin)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("/fixture/server.crt", "/fixture/server.key")
    secure.socket = context.wrap_socket(secure.socket, server_side=True)
    secure.serve_forever()


def main():
    with tempfile.TemporaryDirectory(dir="/private/tmp") as folder:
        root = Path(folder).resolve()
        spki = prepare(root)
        shutil.copy(__file__, root / "fixture.py")
        container = "cenbrowserhub-vpn-test-" + uuid.uuid4().hex
        start = ("set -e; apk add --no-cache openvpn dnsmasq python3; "
                 "dnsmasq --no-resolv --address=/#/10.66.0.1; python3 /fixture/fixture.py --serve & "
                 "openvpn --cd /fixture --config server.conf; wait")
        run("docker", "run", "-d", "--rm", "--name", container, "--cap-add", "NET_ADMIN",
            "--device", "/dev/net/tun", "-p", "127.0.0.1::1194/tcp", "-v", f"{root}:/fixture:ro",
            "alpine:3.22", "sh", "-c", start)
        try:
            for _ in range(90):
                logs = run("docker", "logs", container, capture_output=True).stdout
                if b"Initialization Sequence Completed" in logs:
                    break
                time.sleep(1)
            else:
                raise RuntimeError("Local OpenVPN server did not start")
            check(root, container, spki)
        finally:
            run("docker", "rm", "-f", container)


if __name__ == "__main__":
    if sys.argv[1:] == ["--serve"]:
        serve()
    else:
        main()
