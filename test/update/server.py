#!/usr/bin/env python3
# Test HTTP server: files of a directory, with byte ranges, a request log, and a "cut" hook:
# when DIR/../cut holds N, the next *.delta response ends after N bytes (the length it
# announced stays whole), once. When DIR/../swapsig holds a path, the first channel.json.minisig
# served is the one in DIR, and the file at that path replaces it afterwards (a publisher that
# swaps the channel and its signature one after the other).
import os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

root, port, log = sys.argv[1], int(sys.argv[2]), sys.argv[3]
swapf = os.path.join(os.path.dirname(root.rstrip('/')), 'swapsig')
cutf = os.path.join(os.path.dirname(root.rstrip('/')), 'cut')


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        rng = self.headers.get('Range', '')
        with open(log, 'a') as f:
            f.write('GET %s %s\n' % (self.path, rng))
        p = os.path.join(root, self.path.lstrip('/'))
        if not os.path.isfile(p):
            self.send_response(404); self.end_headers(); return
        data = open(p, 'rb').read()
        start = 0
        if rng.startswith('bytes='):
            start = int(rng[6:].split('-')[0])
            self.send_response(206)
            self.send_header('Content-Range', 'bytes %d-%d/%d' % (start, len(data) - 1, len(data)))
        else:
            self.send_response(200)
        body = data[start:]
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.path.endswith('.delta') and os.path.exists(cutf):
            n = int(open(cutf).read().strip())
            os.remove(cutf)
            body = body[:n]
        self.wfile.write(body)
        self.wfile.flush()
        if self.path.endswith('/channel.json.minisig') and os.path.exists(swapf):
            good = open(swapf).read().strip()
            os.remove(swapf)
            os.replace(good, p)
        self.close_connection = True


HTTPServer(('127.0.0.1', port), H).serve_forever()
