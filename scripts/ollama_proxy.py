#!/usr/bin/env python3
"""Loopback-only Tailscale Serve bridge for the two Ollama APIs the agent needs."""

import argparse
import http.client
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class OllamaHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    upstream_port = 11434
    max_body = 16 * 1024

    def do_GET(self):
        if self.path != "/api/tags":
            self.send_error(404, "Only model listing is available through this endpoint")
            return
        self.forward()

    def do_POST(self):
        if self.path != "/api/pull":
            self.send_error(404, "Only model pulls are available through this endpoint")
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length < 1 or length > self.max_body:
                raise ValueError("request body size is invalid")
            payload = json.loads(self.rfile.read(length))
            model = payload.get("model")
            if (
                not isinstance(model, str)
                or not model.strip()
                or len(model) > 256
                or any(ord(char) < 32 for char in model)
            ):
                raise ValueError("a valid Ollama model tag is required")
            body = json.dumps({"model": model.strip(), "stream": True}).encode()
        except (ValueError, json.JSONDecodeError) as error:
            self.send_error(400, str(error))
            return
        self.forward(body)

    def forward(self, body=None):
        upstream = http.client.HTTPConnection("127.0.0.1", self.upstream_port, timeout=1800)
        headers = {"Host": f"localhost:{self.upstream_port}"}
        if body is not None:
            headers["Content-Type"] = "application/json"
        try:
            upstream.request(self.command, self.path, body=body, headers=headers)
            response = upstream.getresponse()
            self.send_response(response.status, response.reason)
            for name, value in response.getheaders():
                if name.lower() not in {"connection", "keep-alive", "transfer-encoding", "server", "date"}:
                    self.send_header(name, value)
            self.send_header("Connection", "close")
            self.end_headers()
            while chunk := response.read(64 * 1024):
                self.wfile.write(chunk)
                self.wfile.flush()
        except (OSError, http.client.HTTPException) as error:
            if not self.wfile.closed:
                self.close_connection = True
        finally:
            upstream.close()

    def log_message(self, format_string, *args):
        print(f"[ollama-management-proxy] {self.address_string()} {format_string % args}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--listen-port", type=int, default=11435)
    parser.add_argument("--ollama-port", type=int, default=11434)
    args = parser.parse_args()
    OllamaHandler.upstream_port = args.ollama_port
    server = ThreadingHTTPServer(("127.0.0.1", args.listen_port), OllamaHandler)
    print(f"Ollama management proxy listening on 127.0.0.1:{args.listen_port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
