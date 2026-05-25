#!/usr/bin/env python3
import http.server
import os
import ssl
import threading
from functools import partial

ROOT = "/var/www/letsencrypt"
CERT = "/etc/filebrowser/tls/filebrowser.crt"
KEY = "/etc/filebrowser/tls/filebrowser.key"


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print(
            "%s - - [%s] %s"
            % (self.client_address[0], self.log_date_time_string(), fmt % args),
            flush=True,
        )


def serve(port, tls=False):
    handler = partial(Handler, directory=ROOT)
    httpd = http.server.ThreadingHTTPServer(("0.0.0.0", port), handler)
    if tls:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(CERT, KEY)
        httpd.socket = context.wrap_socket(httpd.socket, server_side=True)
    print(f"file portal listening on {port} tls={tls}", flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    os.chdir(ROOT)
    threads = [
        threading.Thread(target=serve, args=(80, False), daemon=True),
        threading.Thread(target=serve, args=(443, True), daemon=True),
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
