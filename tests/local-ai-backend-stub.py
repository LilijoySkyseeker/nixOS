"""VM-only child: identify the exclusive router backend and its lifetime."""
import argparse
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

parser = argparse.ArgumentParser()
parser.add_argument('--port', type=int, required=True)
parser.add_argument('-m', dest='model', required=True)
args, _ = parser.parse_known_args()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send(self, body):
        raw = json.dumps(body).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        self.send({'status': 'ok'})

    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length', '0')))
        identity = json.dumps({'pid': os.getpid(), 'path': args.model})
        self.send({'choices': [{'message': {'role': 'assistant', 'content': identity},
                                'finish_reason': 'stop'}]})


HTTPServer(('127.0.0.1', args.port), Handler).serve_forever()
