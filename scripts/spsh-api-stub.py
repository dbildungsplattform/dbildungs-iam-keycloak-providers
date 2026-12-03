"""Stub of the SPSH backend endpoint used by the SPSH mappers, for integration tests.

POST /v2/keycloakinternal/externaldata  returns fixed person data; personId echoes the requested sub.
GET  /_stub/requests                    returns all received externaldata request bodies.
PUT  /_stub/fail-subs                   JSON list of subs that get HTTP 503 instead of data.
GET  /_stub/health                      liveness check.

Environment: STUB_API_KEY (required api-key header value), STUB_PORT (default 8000).
"""

import http.server
import json
import os

EXTERNAL_DATA_PATH = "/v2/keycloakinternal/externaldata"
PERSON = {
    "vorname": "Integration",
    "nachname": "Lehrkraft",
    "emailAdresse": "integration.lehrkraft@schule-sh.example",
    "rollenart": "LEHR",
    "dienststellenNummern": ["0706054", "0702948"],
}


class SpshApiStub(http.server.BaseHTTPRequestHandler):
    requests = []
    fail_subs = set()

    def send_json(self, code, body):
        payload = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def read_json(self):
        return json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"null")

    def do_GET(self):
        if self.path == "/_stub/health":
            self.send_json(200, {"status": "ok"})
        elif self.path == "/_stub/requests":
            self.send_json(200, SpshApiStub.requests)
        else:
            self.send_json(404, {"error": "not found"})

    def do_PUT(self):
        if self.path != "/_stub/fail-subs":
            self.send_json(404, {"error": "not found"})
            return
        SpshApiStub.fail_subs = set(self.read_json())
        self.send_json(200, sorted(SpshApiStub.fail_subs))

    def do_POST(self):
        if self.path != EXTERNAL_DATA_PATH:
            self.send_json(404, {"error": "not found"})
            return
        if self.headers.get("api-key") != os.environ["STUB_API_KEY"]:
            self.send_json(401, {"error": "invalid api-key"})
            return
        body = self.read_json()
        SpshApiStub.requests.append(body)
        if body.get("sub") in SpshApiStub.fail_subs:
            self.send_json(503, {"error": "stubbed backend failure"})
            return
        person = {**PERSON, "personId": body.get("sub")}
        if not body.get("includeEmailAddress"):
            del person["emailAdresse"]
        self.send_json(200, person)


def main():
    port = int(os.environ.get("STUB_PORT", "8000"))
    os.environ["STUB_API_KEY"]  # fail fast if unset
    server = http.server.ThreadingHTTPServer(("0.0.0.0", port), SpshApiStub)
    print(f"SPSH API stub listening on port {port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
