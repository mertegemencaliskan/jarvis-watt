"""Runs the real command against a small fake model server on this Mac."""
import json, os, subprocess, tempfile, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

active, foreign, lock = 0, 0, threading.Lock()


class Fake(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def send(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

    def do_GET(self):
        if self.path == "/status":
            self.send({"instance": {"model": "/Users/someone/models/fake-4bit"}, "active_requests": [{"phase": "decode"}] * (active + foreign)})
        else: self.send({}, 404)

    def do_POST(self):
        global active
        self.rfile.read(int(self.headers["Content-Length"]))
        with lock: active += 1
        try:
            time.sleep(0.4)
            out = b'data: {"choices":[{"delta":{"content":"hi"},"finish_reason":"stop"}]}\n\ndata: {"choices":[],"usage":{"completion_tokens":40}}\n\ndata: [DONE]\n\n'
        finally:
            with lock: active -= 1
        self.send_response(200); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)


server = ThreadingHTTPServer(("127.0.0.1", 0), Fake)
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{server.server_port}/v1"
tool = os.path.join(os.path.dirname(__file__), "..", "build", "jarvis-watt")
with tempfile.TemporaryDirectory() as d:
    f = os.path.join(d, "out.json")
    r = subprocess.run([tool, "bench", "--url", url, "--runs", "2", "--seconds", "2", "--json", f], capture_output=True, text=True, timeout=90)
    assert r.returncode == 0, r.stderr
    j = json.load(open(f)); one, two = j["summary"]
    assert [one["valid"], two["valid"]] == [2, 2], j
    assert 60 < one["tokensPerSecond"]["median"] < 101, one
    assert 1.6 < two["tokensPerSecond"]["median"] / one["tokensPerSecond"]["median"] < 2.2, j["summary"]
    assert "/Users/" not in r.stdout + open(f).read() and os.uname().nodename not in open(f).read()
    print("ok    bench counts tokens and lanes correctly, no private paths in the report")
    foreign = 1
    r = subprocess.run([tool, "bench", "--url", url, "--runs", "1", "--seconds", "1"], capture_output=True, text=True, timeout=60)
    assert r.returncode == 1 and "busy" in r.stderr, r.stderr
    print("ok    bench refuses to measure while something else uses the server")
