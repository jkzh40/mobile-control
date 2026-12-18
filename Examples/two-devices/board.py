#!/usr/bin/env python3
"""A message board that two devices share, for message-across-devices.json.

The page shows the last message sent, and checks for a new one twice a
second. Its field and Send button post a message. /reset clears the
message and serves the page, so each run starts from Waiting.

Usage: board.py [port]    (default 8765; serves every interface)
Exits: 0 on Ctrl-C.
"""

import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAGE = b"""<!doctype html>
<html><head><meta name="viewport" content="width=device-width"><title>Board</title></head>
<body style="font: 24px -apple-system">
<h1 id="message">Waiting</h1>
<form id="form"><input id="text" aria-label="Message"> <button type="submit">Send</button></form>
<script>
async function poll() {
  try { document.getElementById("message").textContent = (await (await fetch("/message")).text()) || "Waiting" }
  catch (error) {}
  setTimeout(poll, 500)
}
document.getElementById("form").onsubmit = event => {
  event.preventDefault()
  fetch("/message", {method: "POST", body: document.getElementById("text").value})
}
poll()
</script></body></html>
"""

message = b""


class Board(BaseHTTPRequestHandler):
    def do_GET(self):
        global message
        if self.path == "/reset":
            message = b""
        self.reply(message if self.path == "/message" else PAGE, "text/plain" if self.path == "/message" else "text/html")

    def do_POST(self):
        global message
        message = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.reply(b"", "text/plain")

    def reply(self, body, kind):
        self.send_response(200)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    try:
        ThreadingHTTPServer(("", int(sys.argv[1]) if len(sys.argv) > 1 else 8765), Board).serve_forever()
    except KeyboardInterrupt:
        pass
