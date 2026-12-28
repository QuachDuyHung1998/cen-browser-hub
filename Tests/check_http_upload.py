"""Check progressing and idle plaintext HTTP uploads through the worker's relay."""
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import select
import subprocess
import sys
import threading
import time


class Upstream(BaseHTTPRequestHandler):
    def do_POST(self):
        size = int(self.headers["Content-Length"])
        received = self.rfile.read(size)
        if len(received) != size:
            return
        body = str(len(received)).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def upload(port, idle):
    conn = HTTPConnection("127.0.0.1", port, timeout=45)
    try:
        chunk = bytes(4096)
        chunks = 8
        conn.putrequest("POST", "http://upload.cen.invalid/file")
        conn.putheader("Content-Length", str(chunks * len(chunk)))
        conn.endheaders(chunk)
        if not idle:
            for _ in range(chunks - 1):
                time.sleep(5)
                conn.send(chunk)
        response = conn.getresponse()
        return response.status, response.read()
    finally:
        conn.close()


with ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    command = [sys.argv[1], "--http-upload-fixture", str(server.server_port)]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as worker:
        try:
            assert select.select([worker.stdout], [], [], 10)[0], "Relay did not start"
            port = int(worker.stdout.readline())
            with ThreadPoolExecutor(max_workers=2) as pool:
                idle = pool.submit(upload, port, True)
                progressing = pool.submit(upload, port, False)
                assert idle.result() == (504, b"")
                assert progressing.result() == (200, b"32768")
        finally:
            worker.stdin.close()
            worker.wait(timeout=10)
    assert worker.returncode == 0
print("PASS 35-second HTTP upload completes while an idle request times out independently")
