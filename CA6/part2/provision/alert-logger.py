#!/usr/bin/env python3
"""CA6 Part 2 - minimal webhook receiver for Alertmanager.

Listens on 127.0.0.1:5001 and writes one line per notification to stdout (systemd journal):
the receiver (URL path), the status (firing/resolved), the group key and the alerts it contains.
See the notifications with:  journalctl -u alert-logger -f
"""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        alerts = ", ".join(
            "%s@%s(%s)" % (a["labels"].get("alertname"), a["labels"].get("instance", "?"), a["status"])
            for a in body["alerts"]
        )
        print("[receiver=%s] status=%s group=%s alerts=%d -> %s" % (
            self.path.strip("/"), body["status"], body.get("groupLabels", {}), len(body["alerts"]), alerts,
        ), flush=True)
        self.send_response(200)
        self.end_headers()

    def log_message(self, *args):  # silence the default access log
        pass


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 5001), Handler).serve_forever()