"""Capture Pi's emitted options and complete its request without retries."""
import http.server
import json
import sys


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        keys = ("chat_template_kwargs", "temperature", "top_p", "presence_penalty",
                "reasoning_effort", "max_completion_tokens", "model")
        with open(sys.argv[1], "a") as receipt:
            receipt.write(json.dumps({key: body.get(key) for key in keys}) + "\n")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        chunk = {"id": "test", "object": "chat.completion.chunk", "model": body["model"],
                 "choices": [{"index": 0, "delta": {"role": "assistant", "content": "ok"},
                              "finish_reason": "stop"}]}
        self.wfile.write(("data: " + json.dumps(chunk) + "\n\ndata: [DONE]\n\n").encode())

    def log_message(self, *_):
        pass


http.server.HTTPServer(("127.0.0.1", 18093), Handler).serve_forever()
