"""Disposable local HTTPS and HTTP forward proxies with HTTPS origins."""
import base64
import http.server
import html
import json
import hashlib
import subprocess
import select
import socket
import socketserver
import ssl
import sys
import threading
import time
from pathlib import Path

root = Path(sys.argv[1])
subprocess.run(['openssl','req','-new','-newkey','rsa:2048','-nodes','-x509','-days','1',
                '-subj','/CN=Cen Browser Hub fixture','-keyout',str(root/'key.pem'),'-out',str(root/'cert.pem')],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
cert = (root/'cert.pem').read_text()
(root/'cert.der').write_bytes(ssl.PEM_cert_to_DER_cert(cert))
pub = subprocess.check_output(['openssl','x509','-pubkey','-noout','-in',str(root/'cert.pem')])
der = subprocess.check_output(['openssl','pkey','-pubin','-outform','DER'],input=pub)
(root/'spki').write_text(base64.b64encode(hashlib.sha256(der).digest()).decode())
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(str(root / 'cert.pem'), str(root / 'key.pem'))


class Origin(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass

    def do_GET(self):
        host = self.headers.get('Host', '')
        if ('ipwho.is' in host or 'ipinfo.io' in host) and (root / ('failPrimary' + self.server.label)).exists():
            self.send_error(503)
            return
        if any(h in host for h in ('ipwho.is', 'ipinfo.io', 'ipify.org')):
            data = (root / ('ip' + self.server.label)).read_bytes()
            self.respond(data, 'application/json')
        elif 'checkip.amazonaws.com' in host:
            raw = (root / ('ip' + self.server.label)).read_text()
            try:
                ip = json.loads(raw)['ip'] + '\n'
            except Exception:
                ip = raw
            self.respond(ip.encode(), 'text/plain')
        else:
            with (root / 'requests').open('a') as f:
                print(self.server.label, self.command, self.path, file=f)
            language = html.escape(self.headers.get('Accept-Language', ''), quote=True)
            page = (f'<script data-accept="{language}">'
                    'window.firstRead = [navigator.language, navigator.languages[0], '
                    'document.currentScript.dataset.accept.split(",")[0], '
                    'Intl.DateTimeFormat().resolvedOptions().timeZone]</script>')
            self.respond(page.encode(), 'text/html')

    def do_POST(self):
        received = 0
        size = int(self.headers.get('Content-Length', '0'))
        while received < size:
            chunk = self.rfile.read(min(size-received, 32768))
            if not chunk:
                break
            received += len(chunk)
            if received == len(chunk):
                (root / ('started' + self.server.label)).touch()
            time.sleep(.015)
        if received == size:
            with (root / 'requests').open('a') as f:
                print(self.server.label, 'POST', size, file=f)
            self.respond(b'ok', 'text/plain')

    def respond(self, data, kind):
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(data)


class Gateway(socketserver.BaseRequestHandler):
    def handle(self):
        client = ctx.wrap_socket(self.request, server_side=True) if self.server.use_tls else self.request
        with client:
            client.settimeout(8)
            header = b''
            while b'\r\n\r\n' not in header and len(header) < 65536:
                block = client.recv(4096)
                if not block:
                    return
                header += block
            host = header.split(b' ', 2)[1].split(b':')[0]
            if b'Proxy-Authorization: Basic ' + base64.b64encode(b'tester:secret') not in header:
                client.sendall(b'HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n')
                return
            if host not in (b'ipwho.is', b'ipinfo.io', b'api64.ipify.org', b'api.ipify.org', b'checkip.amazonaws.com', b'web.cen.invalid'):
                client.sendall(b'HTTP/1.1 403 Test Fixture\r\nContent-Length: 0\r\n\r\n')
                return
            with socket.create_connection(('127.0.0.1', self.server.origin)) as remote:
                client.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
                while not (root / ('offline' + self.server.label)).exists():
                    active = select.select([client, remote], [], [], .05)[0]
                    if self.server.use_tls and client.pending() and client not in active:
                        active.append(client)
                    for src in active:
                        data = src.recv(65536)
                        if not data:
                            return
                        (remote if src is client else client).sendall(data)


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass


ports = []
fixtures = [
    ('A', {'ip': '192.0.2.1', 'country': 'US', 'timezone': 'America/New_York', 'latitude': 40.7128, 'longitude': -74.0060}),
    ('B', {'ip': '192.0.2.2', 'country': 'JP', 'timezone': 'Asia/Tokyo', 'latitude': 35.6762, 'longitude': 139.6503}),
]
for label, payload in fixtures:
    (root / ('ip' + label)).write_text(json.dumps(payload))
    origin = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Origin)
    origin.label = label
    origin.socket = ctx.wrap_socket(origin.socket, server_side=True)
    origin.handle_error = lambda *args: None
    threading.Thread(target=origin.serve_forever, daemon=True).start()
    proxy = Server(('127.0.0.1', 0), Gateway)
    proxy.use_tls = label == 'A'
    proxy.origin = origin.server_port
    proxy.label = label
    threading.Thread(target=proxy.serve_forever, daemon=True).start()
    ports.append(proxy.server_address[1])


class Canary(socketserver.BaseRequestHandler):
    def handle(self):
        (root / "direct-access").touch()


canary = Server(("127.0.0.1", 0), Canary)
threading.Thread(target=canary.serve_forever, daemon=True).start()
print(json.dumps(ports + [canary.server_address[1]]), flush=True)
sys.stdin.read()
