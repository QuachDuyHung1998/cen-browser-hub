"""Exercise the shipped HTTPS observer on loopback with a disposable certificate."""
from pathlib import Path
import http.client
import json
import re
import ssl
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    cert, key = root / "cert.pem", root / "key.pem"
    subprocess.run(["openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-x509", "-days", "1",
                    "-subj", "/CN=localhost", "-out", str(cert), "-keyout", str(key)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    context = ssl.create_default_context(cafile=str(cert))
    server = subprocess.Popen(["/usr/bin/python3", "tools/probe_server.py", "--cert", str(cert),
                               "--key", str(key), "--port", "0"], stdout=subprocess.PIPE, text=True)
    try:
        match = re.fullmatch(r"Open https://<server-host>:(\d+)(/[\w-]+/)", server.stdout.readline().strip())
        assert match, "observer did not announce its listening address"
        port, path = match.groups()
        connection = http.client.HTTPSConnection("localhost", int(port), context=context, timeout=5)
        connection.request("GET", path)
        page = connection.getresponse()
        assert page.status == 200 and b"127.0.0.1" in page.read()
        assert json.loads(server.stdout.readline())["event"] == "page"
        connection.request("POST", path + "upload?profile=A&run=smoke&offset=0", b"x" * 1048576,
                           {"X-Forwarded-For": "192.0.2.99"})
        response = connection.getresponse()
        assert response.status == 200
        assert json.loads(response.read()) == {"ip": "127.0.0.1", "bytes": 1048576}
        record = json.loads(server.stdout.readline())
        assert record["profile"] == "A" and record["bytes"] == record["expected"] == 1048576
        connection.close()
        print("PASS shipped HTTPS observer measures peer and streamed upload")
    finally:
        server.terminate()
        server.wait(timeout=5)
