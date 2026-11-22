#!/usr/bin/env python3
"""HTTPS peer-IP and streamed upload observer. Uses the TCP peer, never forwarded headers."""
import argparse
import datetime
import ipaddress
import json
import secrets
import ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, parse_qs

PAGE = """<!DOCTYPE html><html lang="vi"><meta charset="utf-8"><title>Kiểm tra đường truyền</title>
<style>body{font:17px system-ui;max-width:44rem;margin:8vh auto;padding:1rem}label,button,output{display:block;margin:1rem 0}progress{width:100%}</style>
<h1>Kiểm tra đường truyền</h1><p>IP nguồn của lần mở trang: <strong>PEER</strong></p>
<label>Profile <input id="name" placeholder="A hoặc B"></label>
<label>Tệp thử <input type="file" id="file"></label>
<button id="start">Tải tệp thử</button><progress id="progress" value="0" max="1"></progress><output id="status"></output>
<script>
const el = id => document.getElementById(id);
let offset = 0, run = '', began = 0;
el('file').onchange = () => {offset = 0; run = ''; el('progress').value = 0};
el('start').onclick = async () => {
  const file = el('file').files[0];
  if (!file || !el('name').value.trim()) {el('status').textContent = 'Chọn tệp và nhập tên profile.'; return}
  if (!run) {run = crypto.randomUUID(); began = performance.now()}
  el('start').disabled = el('file').disabled = el('name').disabled = true;
  try {
    while (offset < file.size) {
      const chunk = file.slice(offset, offset + 1024 * 1024);
      const query = new URLSearchParams({profile:el('name').value, run, offset});
      const res = await fetch('upload?' + query, {method:'POST', body:chunk});
      if (!res.ok) throw Error('HTTP ' + res.status);
      const observed = await res.json();
      offset += observed.bytes;
      el('progress').value = offset / file.size;
      el('status').textContent = offset + ' / ' + file.size + ' byte · IP ' + observed.ip;
    }
    el('status').textContent += ' · ' + ((performance.now()-began)/1000).toFixed(1) + ' giây';
  } catch (e) {el('status').textContent = 'Tạm dừng tại byte ' + offset + '. Kiểm tra lại IP rồi bấm tiếp tục. ' + e.message}
  finally {
    el('start').textContent = offset === file.size ? 'Hoàn tất' : 'Tiếp tục tải';
    el('start').disabled = offset === file.size; el('file').disabled = el('name').disabled = false;
  }
}; el('file').addEventListener('change', () => {el('start').disabled = false; el('start').textContent = 'Tải tệp thử'});
</script></html>"""


class ProbeServer(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def event(self, kind, **details):
        print(json.dumps(dict(time=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                              event=kind, ip=self.client_address[0], **details)), flush=True)

    def reply(self, content, mime, status=200):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(content)

    def do_GET(self):
        if urlsplit(self.path).path != self.server.prefix + "/":
            self.send_error(404)
            return
        peer = str(ipaddress.ip_address(self.client_address[0]))
        self.event("page")
        self.reply(PAGE.replace("PEER", peer).encode(), "text/html; charset=utf-8")

    def do_POST(self):
        path = urlsplit(self.path)
        if path.path != self.server.prefix + "/upload":
            self.send_error(404)
            return
        try:
            length = int(self.headers["Content-Length"])
            if not 0 < length <= 1024 * 1024:
                raise ValueError()
        except (TypeError, ValueError):
            self.send_error(400)
            return
        query = parse_qs(path.query)
        details = {field: query.get(field, [""])[0][:120] for field in ("profile", "run", "offset")}
        received = 0
        self.connection.settimeout(30)
        try:
            while received < length:
                data = self.rfile.read1(min(65536, length - received))
                if not data:
                    break
                received += len(data)
        except (ConnectionError, TimeoutError, ssl.SSLError, OSError):
            pass
        finally:
            self.event("upload", bytes=received, expected=length, **details)
        if received == length:
            try:
                self.reply(json.dumps(dict(ip=self.client_address[0], bytes=received)).encode(), "application/json")
            except (ConnectionError, ssl.SSLError, OSError):
                pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cert", required=True)
    parser.add_argument("--key", required=True)
    parser.add_argument("--port", type=int, default=8443)
    args = parser.parse_args()
    server = ProbeServer(("0.0.0.0", args.port), Handler)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(args.cert, args.key)
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    server.prefix = "/" + secrets.token_urlsafe(18)
    print("Open https://<server-host>:" + str(server.server_port) + server.prefix + "/", flush=True)
    server.serve_forever()
