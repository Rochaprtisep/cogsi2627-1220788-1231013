#!/usr/bin/env python3
"""CA6 alternative solution - minimal webhook receiver for the Zabbix notifications.

Same role as the Alertmanager receiver of Part 2: listens on 127.0.0.1:5001 and writes one line per
notification to stdout (systemd journal) with the receiver (URL path = route), the status
(firing/resolved), the severity, the host and the problem. The JSON is built by the webhook media type
"CA6 alert-logger webhook" (config/zabbix/mediatypes.yaml).
See the notifications with:  journalctl -u alert-logger -f
"""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])) or b"{}")
        print("[receiver=%s] status=%s severity=%s host=%s alert=\"%s\" groups=\"%s\"%s (eventid=%s, action=\"%s\")" % (
            self.path.strip("/"), body.get("status"), body.get("severity"), body.get("host"), body.get("alert"),
            body.get("groups"),
            " duration=%s" % body.get("duration") if body.get("status") == "resolved" else "",
            body.get("eventid"), body.get("action"),
        ), flush=True)
        self.send_response(200)
        self.end_headers()

    def log_message(self, *args):  # silence the default access log
        pass


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 5001), Handler).serve_forever()
