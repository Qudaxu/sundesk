import base64
import hashlib
import http.client
import json
import ssl
import sys
import uuid

"""Exercise the isolated Swift G2 test host using pinned, bounded HTTP transfers."""

p = json.load(sys.stdin)
payload_size = 4 * 1024 ** 3
chunk = bytes(range(256)) * (4096)
auth = {"Authorization": "Bearer " + p["token"], "X-SunDeck-Generation": "2"}
def request(method, route, body=None, headers=None):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    conn = http.client.HTTPSConnection("127.0.0.1", p["port"], context=context, timeout=120)
    conn.connect()
    assert hashlib.sha256(conn.sock.getpeercert(binary_form=True)).hexdigest() == p["fingerprint"]
    conn.request(method, "/api/v1/fs/" + route, body=body, headers=auth | (headers or {}))
    return conn, conn.getresponse()

digest = hashlib.sha256()
for _ in range(payload_size // len(chunk)):
    digest.update(chunk)
metadata = {"root_id": p["root"], "path": "payload.bin", "size_bytes": payload_size,
            "conflict":"keep_both", "transfer_id": str(uuid.uuid4()), "sha256": digest.hexdigest()}
wire = base64.urlsafe_b64encode(json.dumps(metadata).encode()).decode().rstrip("=")
conn, response = request("POST","upload", (chunk for _ in range(payload_size // len(chunk))),
                         {"Content-Type":"application/octet-stream", "X-SunDeck-Metadata":wire,
                          "X-SunDeck-Require-Absent":"1", "Content-Length":str(payload_size)})
assert response.status == 201, (response.status, response.read(1024))
assert json.load(response)["status"] == "completed"
conn.close()
print("TLS upload committed", payload_size, flush=True)
conn, response = request("POST", "stat-batch",
                         json.dumps({"root_id": p["root"], "paths": ["payload.bin"]}),
                         {"Content-Type": "application/json"})
assert response.status == 200, response.status
entry = json.load(response)["entries"][0]
assert entry["size_bytes"] == payload_size
conn.close()
fields = {"root_id":p["root"], "path":"payload.bin", "revision":entry["revision"]}
conn, response = request("POST", "download", json.dumps(fields), {"Content-Type":"application/json"})
assert response.status == 200, response.status
assert response.getheader("Content-Length") == str(payload_size)
received = 0
download = hashlib.sha256()
while data := response.read(1 << 20):
    received += len(data)
    download.update(data)
assert received == payload_size and download.digest() == digest.digest()
conn.close()
print("TLS download verified", received, download.hexdigest(), flush=True)
