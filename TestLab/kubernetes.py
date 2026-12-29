"""Loopback-only Kubernetes API fixture for the lab-kubernetes session."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from urllib.parse import urlsplit


def pod(name, namespace, ready):
    return {
        "metadata": {"name": name, "namespace": namespace, "uid": f"{namespace}-{name}",
                     "labels": {"app": name, "tier": "backend"}, "creationTimestamp": "2026-12-28T10:00:00Z",
                     "ownerReferences": [{"kind": "ReplicaSet", "name": f"{name}-7c854", "controller": True}]},
        "spec": {"nodeName": "lab-node-01", "serviceAccountName": "default",
                 "restartPolicy": "Always", "schedulerName": "default-scheduler",
                 "volumes": [{"name": "cache", "emptyDir": {}}],
                 "containers": [{"name": "app", "image": "example.invalid/app:1.2",
                                 "resources": {"requests": {"cpu": "100m", "memory": "128Mi"},
                                               "limits": {"cpu": "500m", "memory": "512Mi"}},
                                 "volumeMounts": [{"name": "cache", "mountPath": "/cache"}],
                                 "ports": [{"containerPort": 8080}]}]},
        "status": {
            "phase": "Running", "podIP": "10.42.0.12", "hostIP": "10.0.0.5",
            "qosClass": "Burstable", "conditions": [{"type": "Ready", "status": "True" if ready else "False"}],
            "containerStatuses": [{
                "name": "app", "ready": ready, "restartCount": 0 if ready else 3,
                "state": {"running": {}} if ready else {"waiting": {"reason": "CrashLoopBackOff"}},
            }],
        },
    }


def metrics(name, namespace):
    return {"metadata": {"namespace": namespace, "name": name},
            "containers": [{"name": "app", "usage": {"cpu": "42m", "memory": "86Mi"}}]}


class API(BaseHTTPRequestHandler):
    def do_GET(self):
        path = urlsplit(self.path).path
        parts = path.split("/")
        namespace = parts[4] if len(parts) > 5 and parts[3] == "namespaces" else None
        namespaces = ["default", "tools", "monitoring"]
        if path == "/api/v1/namespaces":
            items = [{"metadata": {"name": name}} for name in namespaces]
        elif path.startswith("/apis/metrics.k8s.io/") and path.endswith("/pods"):
            selected = parts[5] if "namespaces" in parts else None
            items = [metrics(name, ns) for ns in namespaces if selected in (None, ns)
                     for name in ("web", "worker")]
        elif path.endswith("/pods"):
            items = [pod(name, ns, ready) for ns in namespaces if namespace in (None, ns)
                     for name, ready in [("web", True), ("worker", False)]]
        elif path.startswith("/apis/metrics.k8s.io/"):
            data = metrics(parts[-1], parts[5])
            self.reply(json.dumps(data), "application/json")
            return
        elif "/pods/" in path and not path.endswith("/log"):
            self.reply(json.dumps(pod(parts[-1], namespace, parts[-1] == "web")), "application/json")
            return
        elif path.endswith("/events"):
            items = [{"metadata": {"name": "worker.1", "namespace": namespace},
                      "involvedObject": {"uid": f"{namespace}-worker", "name": "worker", "kind": "Pod"},
                      "type": "Warning", "reason": "BackOff", "count": 3,
                      "message": "Back-off restarting failed container app"}]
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
