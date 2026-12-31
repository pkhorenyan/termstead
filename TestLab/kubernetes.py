"""Loopback-only Kubernetes API fixture for the lab-kubernetes session."""
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import time
from copy import deepcopy
from threading import Lock
from uuid import uuid4
from urllib.parse import parse_qs, urlsplit


KINDS = {
    "namespaces": "Namespace", "storageclasses": "StorageClass", "persistentvolumes": "PersistentVolume",
    "ingressclasses": "IngressClass", "networkpolicies": "NetworkPolicy", "resourcequotas": "ResourceQuota",
    "limitranges": "LimitRange", "horizontalpodautoscalers": "HorizontalPodAutoscaler",
    "poddisruptionbudgets": "PodDisruptionBudget", "priorityclasses": "PriorityClass",
    "serviceaccounts": "ServiceAccount", "roles": "Role", "rolebindings": "RoleBinding",
    "clusterroles": "ClusterRole", "clusterrolebindings": "ClusterRoleBinding",
    "pods": "Pod", "services": "Service", "configmaps": "ConfigMap", "secrets": "Secret", "nodes": "Node", "events": "Event",
    "persistentvolumeclaims": "PersistentVolumeClaim", "ingresses": "Ingress", "deployments": "Deployment",
    "replicasets": "ReplicaSet", "statefulsets": "StatefulSet", "daemonsets": "DaemonSet",
    "jobs": "Job", "cronjobs": "CronJob", "endpointslices": "EndpointSlice",
}


def owner(namespace, kind, name):
    version = "batch/v1" if kind in ("Job", "CronJob") else "apps/v1"
    return {"apiVersion": "v1" if kind == "Service" else version,
            "kind": kind, "name": name, "uid": f"{namespace}-{kind.lower()}-{name}", "controller": True}


def pod(name, namespace, ready):
    return {
        "metadata": {"name": name, "namespace": namespace, "uid": f"{namespace}-{name}",
                     "labels": {"app": name, "tier": "backend"}, "creationTimestamp": "2026-12-28T10:00:00Z",
                     "ownerReferences": [owner(namespace, "ReplicaSet", f"{name}-7c854")]},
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


def failed_run(reason, code):
    finished = datetime.now(timezone.utc) - timedelta(minutes=2)
    return {"terminated": {"reason": reason, "exitCode": code,
                           "finishedAt": finished.strftime("%Y-%m-%dT%H:%M:%SZ")}}


replacement_ids = {}
deletion_lock = Lock()
edits = {}
evicted = set()


def demo_revision():
    return int(time.monotonic() // 8)


def sample_pods(namespace):
    for item in initial_pods(namespace):
        metadata = item["metadata"]
        if (namespace, metadata["name"]) in evicted:
            continue
        if item["spec"]["nodeName"] == "lab-node-02":
            item["spec"].pop("volumes", None)
            for container in item["spec"]["containers"]:
                container.pop("volumeMounts", None)
        metadata["uid"] = replacement_ids.get((namespace, metadata["name"]), metadata["uid"])
        if namespace == "tools" and metadata["name"] == "api-01":
            revision = demo_revision()
            ready = revision % 2 == 0
            status = item["status"]
            status["containerStatuses"][0]["ready"] = ready
            status["conditions"][0]["status"] = "True" if ready else "False"
            metadata["resourceVersion"] = str(revision)
        yield item


def initial_pods(namespace):
    offset = {"default": 12, "tools": 14, "monitoring": 16}[namespace]
    for index, name in enumerate(("web", "worker")):
        item = pod(name, namespace, name == "web")
        if name == "worker":
            item["status"]["containerStatuses"][0]["lastState"] = failed_run("Error", 1)
        item["status"]["podIP"] = f"10.42.0.{offset + index}"
        yield item
    if namespace != "tools":
        return
    for group, count, offset in (("api", 16, 20), ("collector", 12, 40), ("renderer", 12, 60),
                                 ("export", 4, 80), ("cleanup", 2, 84), ("db", 1, 86), ("agent", 2, 87)):
        for index in range(count):
            name = f"{group}-{index:02d}"
            item = pod(name, namespace, True)
            metadata, spec, status = item["metadata"], item["spec"], item["status"]
            metadata["labels"]["app"] = group
            controller = {"export": "Job", "cleanup": "Job", "db": "StatefulSet", "agent": "DaemonSet"}.get(group)
            metadata["ownerReferences"] = [owner(namespace, controller or "ReplicaSet",
                                                  group if controller else f"{group}-7c854")]
            status["podIP"] = f"10.42.{index % 2}.{offset + index}"
            if index % 2:
                spec["nodeName"] = "lab-node-02"
                status["hostIP"] = "10.0.0.6"
            container = spec["containers"][0]
            container["image"] = f"example.invalid/{group}:2.1"
            current = status["containerStatuses"][0]
            current["restartCount"] = index % 3
            if group == "api":
                sidecar = deepcopy(container)
                sidecar.update(name="proxy", image="example.invalid/proxy:1.0", ports=[{"containerPort": 9090}])
                spec["containers"].append(sidecar)
                status["containerStatuses"].append({"name": "proxy", "ready": True,
                                                     "restartCount": 0, "state": {"running": {}}})
            if controller == "Job":
                spec["restartPolicy"] = "Never"
            if group == "export" or (group == "cleanup" and index == 0):
                status["phase"] = "Succeeded"
                current["state"] = {"terminated": {"reason": "Completed", "exitCode": 0}}
            elif group == "renderer" and index >= 10:
                status["phase"] = "Pending"
                current["state"] = {"waiting": {"reason": "ImagePullBackOff"}}
                status.pop("podIP")
            elif group == "collector" and index == 11:
                current["state"] = {"waiting": {"reason": "CrashLoopBackOff"}}
                current["lastState"] = failed_run("OOMKilled", 137)
            if "running" not in current["state"]:
                current["ready"] = False
                status["conditions"][0]["status"] = "False"
            yield item


def metrics(item):
    metadata = item["metadata"]
    name = metadata["name"]
    index = int(name[-2:]) if name[-2:].isdigit() else 0
    containers = []
    for container in item["spec"]["containers"]:
        cpu, memory = (8, 24) if container["name"] == "proxy" else (42 + index * 3, 86 + index * 5)
        containers.append({"name": container["name"], "usage": {"cpu": f"{cpu}m", "memory": f"{memory}Mi"}})
    return {"metadata": {key: metadata[key] for key in ("namespace", "name", "uid")}, "containers": containers}


def events(pods):
    now = datetime.now(timezone.utc)
    for index, item in enumerate(pods):
        metadata = item["metadata"]
        name = metadata["name"]
        state = item["status"]["containerStatuses"][0]["state"]
        if "waiting" in state:
            reason = "BackOff"
            message = ("Back-off pulling image" if state["waiting"]["reason"] == "ImagePullBackOff"
                       else "Back-off restarting failed container app")
            event_type = "Warning"
        else:
            reason, message, event_type = "Started", "Started container app", "Normal"
        yield {"metadata": {"name": f"{name}.1", "namespace": metadata["namespace"]},
               "involvedObject": {"uid": metadata["uid"], "name": name, "kind": "Pod",
                                  "namespace": metadata["namespace"]},
               "lastTimestamp": (now - timedelta(minutes=index + 1)).strftime("%Y-%m-%dT%H:%M:%SZ"),
               "type": event_type, "reason": reason, "count": 3 if event_type == "Warning" else 1,
               "message": message}


def cluster_resources(kind):
    if kind == "persistentvolumes":
        yield {"metadata": {"name": "pv-db"}, "status": {"phase": "Bound"},
               "spec": {"capacity": {"storage": "20Gi"}, "storageClassName": "local-path",
                        "claimRef": {"namespace": "tools", "name": "db-data"},
                        "persistentVolumeReclaimPolicy": "Retain", "accessModes": ["ReadWriteOnce"]}}
    elif kind == "storageclasses":
        yield {"metadata": {"name": "local-path"}, "provisioner": "rancher.io/local-path",
               "volumeBindingMode": "WaitForFirstConsumer", "reclaimPolicy": "Delete"}
    elif kind == "ingressclasses":
        yield {"metadata": {"name": "nginx"}, "spec": {"controller": "k8s.io/ingress-nginx"}}
    elif kind == "priorityclasses":
        yield {"metadata": {"name": "critical-api"}, "value": 10000, "description": "API workloads",
               "globalDefault": False, "preemptionPolicy": "Never"}
    elif kind == "clusterroles":
        yield {"metadata": {"name": "node-reader"},
               "rules": [{"apiGroups": [""], "resources": ["nodes"], "verbs": ["get", "list"]}]}
    elif kind == "clusterrolebindings":
        yield {"metadata": {"name": "lab-monitor"},
               "roleRef": {"kind": "ClusterRole", "name": "node-reader"},
               "subjects": [{"kind": "ServiceAccount", "namespace": "monitoring", "name": "observer"}]}


def resources(kind, namespace):
    def item(name, **fields):
        return {"metadata": {"name": name, "namespace": namespace}, **fields}

    if kind == "resourcequotas":
        yield item("budget", spec={"hard": {"pods": "100", "requests.cpu": "8"}},
                   status={"used": {"pods": str(len(list(sample_pods(namespace)))), "requests.cpu": "400m"}})
    elif kind == "limitranges":
        yield item("container-limits", spec={"limits": [{"type": "Container", "max": {"memory": "2Gi"},
                                                         "defaultRequest": {"cpu": "100m"}}]})
    elif kind == "networkpolicies":
        yield item("web-ingress", spec={"podSelector": {"matchLabels": {"app": "web"}},
                                        "policyTypes": ["Ingress"], "ingress": [{"ports": [{"port": 8080}]}]})
    elif kind == "horizontalpodautoscalers":
        yield item("web", spec={"scaleTargetRef": {"apiVersion": "apps/v1", "kind": "Deployment", "name": "web"},
                                "minReplicas": 1, "maxReplicas": 5,
                                "metrics": [{"type": "Resource", "resource": {"name": "cpu",
                                             "target": {"type": "Utilization", "averageUtilization": 70}}}]},
                   status={"currentReplicas": 1, "desiredReplicas": 1})
    elif kind == "poddisruptionbudgets":
        yield item("web", spec={"minAvailable": 1, "selector": {"matchLabels": {"app": "web"}}},
                   status={"currentHealthy": 1, "desiredHealthy": 1, "disruptionsAllowed": 0})
    elif kind == "serviceaccounts":
        yield item("default")
        yield item("observer", automountServiceAccountToken=False)
    elif kind == "roles":
        yield item("pod-reader", rules=[{"apiGroups": [""], "resources": ["pods"], "verbs": ["get", "list"]}])
    elif kind == "rolebindings":
        yield item("observer", roleRef={"kind": "Role", "name": "pod-reader"},
                   subjects=[{"kind": "ServiceAccount", "namespace": namespace, "name": "observer"}])
    elif kind == "services":
        yield item("web", spec={"selector": {"app": "web"}, "ports": [{"port": 80, "targetPort": 8080}]})
        if namespace == "tools":
            yield item("api", spec={"type": "LoadBalancer", "clusterIP": "10.43.1.20",
                                    "selector": {"app": "api"},
                                    "ports": [{"name": "https", "port": 443, "targetPort": 8080}]})
            yield item("collector", spec={"selector": {"app": "collector"},
                                          "ports": [{"name": "http", "port": 80, "targetPort": 8080}]})
            yield item("db", spec={"clusterIP": "None", "ports": [{"port": 5432}]})
    elif kind == "ingresses":
        for name in (["web", "api"] if namespace == "tools" else ["web"]):
            host = f"{name}.{namespace}.example.invalid"
            port = {"name": "https"} if name == "api" else {"number": 80}
            backend = {"service": {"name": name, "port": port}}
            paths = [{"path": "/", "pathType": "Prefix", "backend": backend}]
            spec = {"ingressClassName": "nginx", "rules": [{"host": host, "http": {"paths": paths}}]}
            if name == "api":
                paths.append({"path": "/collect", "pathType": "Prefix",
                              "backend": {"service": {"name": "collector", "port": {"name": "http"}}}})
                spec["defaultBackend"] = {"service": {"name": "web", "port": {"number": 80}}}
            yield item(name, spec=spec)
    elif kind == "secrets":
        yield item("app-settings", type="Opaque", data={"username": "ZGVtbw==", "password": "ZGVtbw=="})
        yield item("web-tls", type="kubernetes.io/tls", immutable=True, data={"tls.key": "", "tls.crt": ""})
        yield item("empty", type="Opaque")
    elif kind == "configmaps":
        yield item("web-settings", data={"LOG_LEVEL": "info", "PORT": "8080"})
        yield item("region", immutable=True, data={"REGION": "lab-west"})
    elif kind == "persistentvolumeclaims" and namespace == "tools":
        for name, size, phase in (("db-data", "20Gi", "Bound"), ("exports", "5Gi", "Pending")):
            status = {"phase": phase}
            if phase == "Bound":
                status["capacity"] = {"storage": size}
            yield item(name, spec={"volumeName": "pv-db" if phase == "Bound" else "",
                                   "storageClassName": "local-path", "accessModes": ["ReadWriteOnce"],
                                   "resources": {"requests": {"storage": size}}}, status=status)



def endpoint_slices(namespace, selector):
    for service in resources("services", namespace):
        name, spec = service["metadata"]["name"], service["spec"]
        if "selector" not in spec or (selector and selector != f"kubernetes.io/service-name={name}"):
            continue
        endpoints = []
        for item in sample_pods(namespace):
            meta, status = item["metadata"], item["status"]
            if meta["labels"]["app"] != spec["selector"]["app"] or "podIP" not in status:
                continue
            endpoints.append({"addresses": [status["podIP"]],
                              "conditions": {"ready": status["conditions"][0]["status"] == "True"},
                              "targetRef": {"kind": "Pod", "namespace": namespace,
                                            "name": meta["name"], "uid": meta["uid"]}})
        ports = [{"name": port.get("name", ""), "port": port["targetPort"], "protocol": "TCP"}
                 for port in spec["ports"]]
        for start in range(0, len(endpoints), 10):
            yield {"metadata": {"name": f"{name}-{start}", "namespace": namespace,
                                "labels": {"kubernetes.io/service-name": name},
                                "ownerReferences": [owner(namespace, "Service", name)]},
                   "addressType": "IPv4", "ports": ports, "endpoints": endpoints[start:start + 10]}


def workload(kind, namespace):
    name, spec, status = {
        "deployments": ("web", {"replicas": 1}, {"readyReplicas": 1, "availableReplicas": 1, "updatedReplicas": 1}),
        "statefulsets": ("db", {"replicas": 1}, {"readyReplicas": 1, "availableReplicas": 1, "updatedReplicas": 1}),
        "daemonsets": ("agent", {}, {"desiredNumberScheduled": 2, "numberReady": 2,
                                     "numberAvailable": 2, "updatedNumberScheduled": 2}),
        "jobs": ("export", {"completions": 4}, {"succeeded": 4, "conditions": [{"type": "Complete", "status": "True"}]}),
        "cronjobs": ("backup", {"schedule": "0 3 * * *"}, {"lastScheduleTime": "2026-12-29T03:00:00Z"}),
    }[kind]
    metadata = {"name": name, "namespace": namespace, "creationTimestamp": "2026-12-26T10:00:00Z"}
    if kind == "jobs":
        metadata["ownerReferences"] = [owner(namespace, "CronJob", "backup")]
    template = {"spec": {"containers": sample_container_specs("export" if kind == "cronjobs" else name)}}
    if kind in ("deployments", "daemonsets", "statefulsets"):
        metadata["labels"] = {"app": name, "tier": "backend"}
        spec["selector"] = {"matchLabels": {"app": name}}
        template["spec"]["nodeSelector"] = {"kubernetes.io/os": "linux"}
        if kind == "deployments":
            metadata["annotations"] = {"deployment.kubernetes.io/revision": "2"}
            metadata["generation"] = 1
            status["observedGeneration"] = 1
            spec["strategy"] = {"type": "RollingUpdate"}
            status.update(replicas=1, conditions=[{"type": "Available", "status": "True"},
                                                  {"type": "Progressing", "status": "True"}])
        else:
            spec["updateStrategy"] = {"type": "RollingUpdate"}
            template["spec"]["tolerations"] = [{"key": "dedicated", "operator": "Exists", "effect": "NoSchedule"}]
            template["spec"]["affinity"] = {"nodeAffinity": {"requiredDuringSchedulingIgnoredDuringExecution": {
                "nodeSelectorTerms": [{"matchExpressions": [{"key": "kubernetes.io/arch",
                                                             "operator": "In", "values": ["arm64"]}]}]}}}
    if kind == "cronjobs":
        spec["jobTemplate"] = {"spec": {"template": template}}
    else:
        spec["template"] = template
    return {"metadata": metadata, "spec": spec, "status": status}


def workloads(kind, namespace):
    if kind == "replicasets":
        for item in workloads("deployments", namespace):
            name = item["metadata"]["name"]
            item["metadata"].update(name=f"{name}-7c854", ownerReferences=[owner(namespace, "Deployment", name)])
            item["metadata"]["annotations"] = {"deployment.kubernetes.io/revision": "2"}
            item["status"].pop("updatedReplicas")
            yield item
            if name == "web":
                previous = deepcopy(item)
                previous["metadata"].update(name="web-52c11", annotations={
                    "deployment.kubernetes.io/revision": "1", "kubernetes.io/change-cause": "Initial rollout"})
                previous["spec"]["template"]["spec"]["containers"][0]["image"] = "example.invalid/app:1.0"
                previous["spec"]["replicas"] = 0
                previous["status"] = {"replicas": 0, "readyReplicas": 0, "availableReplicas": 0}
                yield previous
        return
    yield workload(kind, namespace)
    if kind == "deployments":
        item = workload(kind, namespace)
        item["metadata"]["name"] = "worker"
        item["metadata"]["labels"]["app"] = "worker"
        item["spec"]["selector"]["matchLabels"]["app"] = "worker"
        item["status"]["conditions"] = [{"type": "Available", "status": "False"}]
        item["status"].update(readyReplicas=0, availableReplicas=0)
        item["spec"]["template"]["spec"]["containers"] = pod("worker", namespace, False)["spec"]["containers"]
        yield item
    if namespace != "tools":
        return
    if kind == "deployments":
        for name, desired, ready in (("api", 16, 16), ("collector", 12, 11), ("renderer", 12, 10)):
            item = workload(kind, namespace)
            item["metadata"]["name"] = name
            item["metadata"]["labels"]["app"] = name
            item["spec"]["selector"]["matchLabels"]["app"] = name
            item["spec"]["replicas"] = desired
            item["spec"]["template"]["spec"]["containers"] = sample_container_specs(name)
            item["status"].update(replicas=desired, readyReplicas=ready, availableReplicas=ready,
                                  updatedReplicas=desired, unavailableReplicas=desired - ready)
            yield item
    elif kind in ("jobs", "cronjobs"):
        item = workload(kind, namespace)
        item["metadata"]["name"] = "cleanup"
        template = {"spec": {"containers": sample_container_specs("cleanup")}}
        if kind == "jobs":
            item["metadata"]["ownerReferences"] = [owner(namespace, "CronJob", "cleanup")]
            item.update(spec={"completions": 2, "template": template}, status={"active": 1, "succeeded": 1})
        else:
            item["spec"].update(schedule="0 0 * * 0", suspend=True, jobTemplate={"spec": {"template": template}})
            item["status"].update(lastScheduleTime="2026-12-27T00:00:00Z",
                                  active=[{"name": "cleanup", "namespace": namespace, "uid": f"{namespace}-job-cleanup"}])
        yield item


def sample_container_specs(group):
    return next(item["spec"]["containers"] for item in sample_pods("tools")
                if item["metadata"]["labels"]["app"] == group)


def container_logs(name, container):
    if (name, container) == ("api-00", "app"):
        return "".join(
            f"10:{i // 60:02d}:{i % 60:02d} {'WARN' if i % 37 == 0 else 'INFO'} "
            f"request={i:04d} GET /orders/{i % 50} status={503 if i % 37 == 0 else 200} "
            f"duration={12 + i % 83}ms\n"
            for i in range(500)
        )
    if (name, container) == ("api-03", "proxy"):
        return "".join(
            f"DEBUG trace={i:04d} upstream=api-03:8080 method=POST path=/v1/events "
            f"bytes={1024 + i} retries={i % 3} result=accepted\n"
            for i in range(350)
        )
    if (name, container) == ("collector-00", "app"):
        return "".join(
            f"INFO batch={i:04d} received={100 + i % 25} exported={100 + i % 25} dropped=0\n"
            for i in range(800)
        )
    return "Starting application\nListening on port 8080\n"


class API(BaseHTTPRequestHandler):
    def request_body(self):
        if self.headers.get("Transfer-Encoding") != "chunked":
            return self.rfile.read(int(self.headers.get("Content-Length", 0)))
        body = bytearray()
        while size := int(self.rfile.readline().split(b";", 1)[0], 16):
            body.extend(self.rfile.read(size))
            self.rfile.readline()
        self.rfile.readline()
        return body

    def do_PATCH(self):
        parts = urlsplit(self.path).path.split("/")
        kind, name = parts[-2:]
        namespace = parts[-3] if kind == "deployments" else ""
        if kind not in ("nodes", "deployments"):
            self.send_error(404)
            return
        patch = json.loads(self.request_body())
        checks = {op["path"]: op["value"] for op in patch if op["op"] == "test"}
        key = (kind, namespace, name)
        with deletion_lock:
            current = edits.get(key)
            if current is None:
                if kind == "nodes":
                    current = {"kind": "Node", "apiVersion": "v1", "metadata": {"name": name, "uid": "node-" + name},
                               "spec": {}}
                else:
                    current = next(item for item in workloads(kind, namespace) if item["metadata"]["name"] == name)
                    current.update(kind="Deployment", apiVersion="apps/v1")
                    current["metadata"]["uid"] = f"{namespace}-deployment-{name}"
                current["metadata"]["resourceVersion"] = "1"
            meta = current["metadata"]
            if checks.get("/metadata/uid") != meta["uid"] or checks.get("/metadata/resourceVersion") != meta["resourceVersion"]:
                self.conflict()
                return
            for op in patch:
                if op["path"] == "/spec/unschedulable":
                    current["spec"]["unschedulable"] = op["value"]
                elif op["path"] == "/spec/template":
                    current["spec"]["template"] = op["value"]
                    meta["annotations"]["deployment.kubernetes.io/revision"] = "3"
                    meta["generation"] = meta.get("generation", 1) + 1
                    current.setdefault("status", {})["observedGeneration"] = meta["generation"]
            meta["resourceVersion"] = str(int(meta["resourceVersion"]) + 1)
            edits[key] = current
        self.reply(json.dumps(current), "application/json")

    def conflict(self):
        self.send_response(409)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"kind":"Status","apiVersion":"v1","status":"Failure","reason":"Conflict","code":409}')

    def do_POST(self):
        parts = urlsplit(self.path).path.split("/")
        if len(parts) != 8 or parts[-1] != "eviction":
            self.send_error(404)
            return
        namespace, name = parts[4], parts[6]
        body = json.loads(self.request_body())
        uid = body.get("deleteOptions", {}).get("preconditions", {}).get("uid")
        with deletion_lock:
            pod = next((p for p in sample_pods(namespace) if p["metadata"]["name"] == name), None)
            if not pod or pod["metadata"]["uid"] != uid:
                self.conflict()
                return
            if parse_qs(urlsplit(self.path).query).get("dryRun") != ["All"]:
                evicted.add((namespace, name))
        self.reply('{"kind":"Status","apiVersion":"v1","status":"Success","code":201}', "application/json", 201)

    def do_PUT(self):
        body = json.loads(self.request_body())
        meta = body["metadata"]
        namespace, name = meta.get("namespace", ""), meta["name"]
        kind = urlsplit(self.path).path.split("/")[-2]
        if kind not in KINDS or body["kind"] != KINDS[kind]:
            self.send_error(400)
            return
        key = (kind, namespace, name)
        with deletion_lock:
            previous = edits.get(key)
            version = previous["metadata"]["resourceVersion"] if previous else "1"
            if meta["resourceVersion"] != version:
                self.send_response(409)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"kind":"Status","apiVersion":"v1","status":"Failure","reason":"Conflict","code":409}')
                return
            meta["resourceVersion"] = str(int(version) + 1)
            edits[key] = body
        self.reply(json.dumps(body), "application/json")

    def do_DELETE(self):
        parts = urlsplit(self.path).path.split("/")
        if len(parts) != 7 or parts[1:4] != ["api", "v1", "namespaces"] or parts[5] != "pods":
            self.send_error(404)
            return
        namespace, name = parts[4], parts[6]
        if namespace not in ("tools", "monitoring", "default"):
            self.send_error(404)
            return
        options = json.loads(self.request_body() or "{}")
        with deletion_lock:
            pod = next((p for p in sample_pods(namespace) if p["metadata"]["name"] == name), None)
            if not pod:
                self.send_error(404)
                return
            if options.get("preconditions", {}).get("uid") != pod["metadata"]["uid"]:
                self.send_response(409)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"kind":"Status","apiVersion":"v1","status":"Failure","reason":"Conflict","code":409}')
                return
            replacement_ids[namespace, name] = str(uuid4())
        self.reply('{"kind":"Status","apiVersion":"v1","status":"Success","code":200}', "application/json")

    def do_GET(self):
        path = urlsplit(self.path).path
        parts = path.split("/")
        name_filter = None
        if (len(parts) >= 3 and parts[-2] in KINDS and parts[-3] != "namespaces"
                and (parts[-2] != "namespaces" or len(parts) == 5)):
            name_filter = parts.pop()
            path = "/".join(parts)
        kind = parts[-1]
        is_metrics = path.startswith("/apis/metrics.k8s.io/")
        namespace = parts[parts.index("namespaces") + 1] if "namespaces" in parts[:-1] else None
        namespaces = ["default", "tools", "monitoring"]
        selected = [ns for ns in namespaces if namespace in (None, ns)]

        nodes = ["lab-node-01", "lab-node-02"]
        query = parse_qs(urlsplit(self.path).query)
        if kind == "pods" and query.get("watch") == ["true"]:
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            try:
                revision = None
                while True:
                    if revision != demo_revision():
                        revision = demo_revision()
                        if "tools" in selected:
                            item = next(p for p in sample_pods("tools") if p["metadata"]["name"] == "api-01")
                            item.update(kind="Pod", apiVersion="v1")
                            event = {"type": "MODIFIED", "object": item}
                            self.wfile.write((json.dumps(event) + "\n").encode())
                    else:
                        self.wfile.write(b"\n")
                    self.wfile.flush()
                    time.sleep(1)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if path == "/api":
            self.reply(json.dumps({"kind": "APIVersions", "versions": ["v1"]}), "application/json")
            return
        if path == "/apis":
            group = {"groupVersion": "apps/v1", "version": "v1"}
            self.reply(json.dumps({"kind": "APIGroupList", "groups": [
                {"name": "apps", "versions": [group], "preferredVersion": group}]}), "application/json")
            return
        if path in ("/api/v1", "/apis/apps/v1"):
            name = "nodes" if path == "/api/v1" else "deployments"
            resource = {"name": name, "singularName": name[:-1], "kind": KINDS[name],
                        "namespaced": name != "nodes", "verbs": ["get", "patch"]}
            self.reply(json.dumps({"kind": "APIResourceList", "groupVersion": path.split("/", 2)[-1],
                                   "resources": [resource]}), "application/json")
            return
        if path == "/api/v1/namespaces":
            items = [{"metadata": {"name": name}, "status": {"phase": "Active"},
                      "spec": {"finalizers": ["kubernetes"]}} for name in namespaces]
        elif path == "/api/v1/nodes":
            items = [{"spec": {"taints": [{"key": "dedicated", "value": "monitoring", "effect": "NoSchedule"}]
                                         if index else []},
                      "metadata": {"name": name, "uid": "node-" + name,
                                  "labels": {"kubernetes.io/hostname": name,
                                  "node-role.kubernetes.io/worker": "",
                                  "topology.kubernetes.io/zone": "lab-west", "kubernetes.io/arch": "arm64"},
                                  "annotations": {"lab.example.invalid/zone": "west"}},
                      "status": {"conditions": [{"type": "Ready", "status": "True", "reason": "KubeletReady"},
                                                {"type": "MemoryPressure", "status": "False"},
                                                {"type": "DiskPressure", "status": "False"}],
                                 "addresses": [{"type": "InternalIP", "address": f"10.0.0.{index + 5}"},
                                               {"type": "Hostname", "address": name}],
                                 "capacity": {"cpu": "4", "memory": "9Gi", "ephemeral-storage": "100Gi",
                                              "hugepages-1Gi": "0", "hugepages-2Mi": "0", "pods": "110"},
                                 "allocatable": {"cpu": "4", "memory": "8Gi", "ephemeral-storage": "90Gi",
                                                 "hugepages-1Gi": "0", "hugepages-2Mi": "0", "pods": "100"},
                                 "nodeInfo": {"kubeletVersion": "v1.34.0", "operatingSystem": "linux",
                                              "architecture": "arm64", "osImage": "Ubuntu 24.04 LTS",
                                              "kernelVersion": "6.8.0-60-generic",
                                              "containerRuntimeVersion": "containerd://2.0.1"}}}
                     for index, name in enumerate(nodes)]
        elif path == "/apis/metrics.k8s.io/v1beta1/nodes":
            items = []
            for name in nodes:
                samples = [container["usage"] for ns in namespaces for item in sample_pods(ns)
                           if item["spec"]["nodeName"] == name and item["status"]["phase"] == "Running"
                           for container in metrics(item)["containers"]]
                cpu = sum(int(usage["cpu"][:-1]) for usage in samples)
                memory = sum(int(usage["memory"][:-2]) for usage in samples)
                items.append({"metadata": {"name": name}, "usage": {"cpu": f"{cpu}m", "memory": f"{memory}Mi"}})
        elif kind in ("deployments", "replicasets", "statefulsets", "daemonsets", "jobs", "cronjobs"):
            selected = namespaces if kind in ("deployments", "replicasets") else ["tools"]
            items = [item for ns in selected if namespace in (None, ns) for item in workloads(kind, ns)]
        elif path.endswith("/pods"):
            pods = [item for ns in selected for item in sample_pods(ns)]
            selector = parse_qs(urlsplit(self.path).query).get("fieldSelector", [""])[0]
            if selector.startswith("spec.nodeName="):
                pods = [pod for pod in pods if pod["spec"]["nodeName"] == selector.split("=", 1)[1]]
            if is_metrics:
                items = [metrics(item) for item in pods if item["status"]["phase"] == "Running"]
            else:
                items = pods
        elif path.endswith("/events"):
            selector = parse_qs(urlsplit(self.path).query).get("fieldSelector", [""])[0]
            items = list(events(item for ns in selected for item in sample_pods(ns)))
            if namespace is None:
                for name in nodes:
                    items.append({"metadata": {"name": name + ".ready", "namespace": "default"},
                                  "involvedObject": {"kind": "Node", "name": name, "uid": "node-" + name},
                                  "lastTimestamp": "2026-12-30T10:00:00Z", "type": "Normal",
                                  "reason": "NodeReady", "message": "Kubelet reports the node is ready."})
            if selector == "type=Warning":
                items = [item for item in items if item["type"] == "Warning"]
            elif selector.startswith("involvedObject.uid="):
                uid = selector.split("=", 1)[1]
                items = [item for item in items if item["involvedObject"]["uid"] == uid]
        elif path.endswith("/log"):
            if "follow=true" in self.path:
                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.end_headers()
                try:
                    container = query.get("container", ["app"])[0]
                    self.wfile.write(container_logs(parts[-2], container).encode())
                    while True:
                        number = int(time.monotonic() * 2)
                        self.wfile.write(f"Request {number} · {parts[-2]}/{container} · ready\n".encode())
                        self.wfile.flush()
                        time.sleep(0.5)
                except (BrokenPipeError, ConnectionResetError):
                    pass
            elif "previous=true" in self.path:
                failure = {"worker": "Database connection timed out. Exiting with code 1.",
                           "collector-11": "Memory limit exceeded. Process killed with exit code 137."}
                self.reply(failure.get(parts[-2], "Previous container exited") + "\n", "text/plain")
            else:
                query = parse_qs(urlsplit(self.path).query)
                container = query.get("container", ["app"])[0]
                output = container_logs(parts[-2], container)
                tail = query.get("tailLines", [""])[0]
                if tail.isdecimal():
                    count = int(tail)
                    output = "".join(output.splitlines(keepends=True)[-count:]) if count else ""
                self.reply(output, "text/plain")
            return
        elif kind == "endpointslices" and path.startswith("/apis/discovery.k8s.io/v1/"):
            selector = parse_qs(urlsplit(self.path).query).get("labelSelector", [""])[0]
            items = [item for ns in selected for item in endpoint_slices(ns, selector)]
        elif kind in ("persistentvolumes", "storageclasses", "ingressclasses", "priorityclasses",
                      "clusterroles", "clusterrolebindings"):
            items = list(cluster_resources(kind))
        elif kind in ("services", "ingresses", "configmaps", "secrets", "persistentvolumeclaims", "resourcequotas",
                      "limitranges", "networkpolicies", "horizontalpodautoscalers", "poddisruptionbudgets",
                      "serviceaccounts", "roles", "rolebindings"):
            items = [item for ns in selected for item in resources(kind, ns)]
        else:
            items = []
        if kind in KINDS and not is_metrics:
            for index, item in enumerate(items):
                item.update(kind=KINDS[kind], apiVersion="/".join(parts[2:4]) if parts[1] == "apis" else "v1")
                meta = item["metadata"]
                meta.setdefault("creationTimestamp", "2026-12-28T10:00:00Z")
                meta.setdefault("uid", f"{meta.get('namespace', '')}-{KINDS[kind].lower()}-{meta['name']}")
                meta.setdefault("resourceVersion", "1")
                edited = edits.get((kind, meta.get("namespace", ""), meta["name"]))
                if edited and edited["metadata"]["uid"] == meta["uid"]:
                    items[index] = {**item, **edited, "metadata": {**meta, **edited["metadata"]},
                                    "spec": {**item.get("spec", {}), **edited.get("spec", {})}}
        if name_filter is not None:
            result = next((item for item in items if item["metadata"]["name"] == name_filter), None)
            if result is None:
                self.send_error(404)
                return
        else:
            result = {"items": items}
        self.reply(json.dumps(result), "application/json")

    def reply(self, body, content_type, status=200):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 18081), API).serve_forever()
