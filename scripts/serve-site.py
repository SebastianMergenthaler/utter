"""Serves site/ on http://localhost:4321 with caching off, so every edit shows on reload.

    python3 scripts/serve-site.py [port]
"""

import functools
import http.server
import os
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "site")
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 4321


class NoCacheHandler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


handler = functools.partial(NoCacheHandler, directory=os.path.normpath(ROOT))
# Loopback only: the site is visible on this Mac, not to the rest of the network.
with http.server.ThreadingHTTPServer(("127.0.0.1", PORT), handler) as server:
    print(f"Utter site on http://localhost:{PORT}", flush=True)
    server.serve_forever()
