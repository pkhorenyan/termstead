"""Loopback-only Kubernetes API fixture for the lab-kubernetes session."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from urllib.parse import urlsplit


def pod(name, namespace, ready):
    return {
        "metadata": {"name": name, "namespace": namespace, "uid": f"{namespace}-{name}"},
        "spec": {"containers": [{"name": "app", "ports": [{"containerPort": 8080}]}]},
        "status": {
            "phase": "Running",
            "containerStatuses": [{
                "name": "app", "ready": ready, "restartCount": 0 if ready else 3,
                "state": {"running": {}} if ready else {"waiting": {"reason": "CrashLoopBackOff"}},
            }],
        },
    }


class API(BaseHTTPRequestHandler):
    def do_GET(self):
        path = urlsplit(self.path).path
        parts = path.split("/")
        namespace = parts[4] if len(parts) > 5 and parts[3] == "namespaces" else None
        namespaces = ["default", "tools", "monitoring"]
        if path == "/api/v1/namespaces":
            items = [{"metadata": {"name": name}} for name in namespaces]
        elif path.endswith("/pods"):
            items = [pod(name, ns, ready) for ns in namespaces if namespace in (None, ns)
                     for name, ready in [("web", True), ("worker", False)]]
        elif path.endswith("/log"):
            self.reply("Starting application\nListening on port 8080\n", "text/plain")
            return
        elif path.endswith("/services"):
            items = [{"metadata": {"name": "web", "namespace": ns},
                      "spec": {"ports": [{"port": 80, "targetPort": 8080}]}}
                     for ns in namespaces if namespace in (None, ns)]
        else:
            items = []
        self.reply(json.dumps({"items": items}), "application/json")

    def reply(self, body, content_type):
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 18081), API).serve_forever()
