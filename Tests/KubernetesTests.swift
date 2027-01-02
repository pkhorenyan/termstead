import Foundation
import Darwin
import Security
import Testing
@testable import Termstead

struct KubernetesTests {
    // Use disposable kubeconfigs and a test dependency, never the user's saved choice.
    private func testKubectl() throws -> URL {
        let path = try #require(["/opt/homebrew/bin/kubectl", "/usr/local/bin/kubectl"]
            .first(where: FileManager.default.isExecutableFile(atPath:)),
            "Install the Kubernetes test dependency with brew install kubectl.")
        return URL(fileURLWithPath: path)
    }

    @Test func firstConnectionUsesValidatedConfigEvenWhenKeychainReadFails() throws {
        struct Unavailable: SessionSecretStore {
            func readSecret(_ account: String) throws -> String? {
                throw KeychainStore.AccessError(status: errSecInteractionNotAllowed)
            }
            func insertSecret(_ secret: String, account: String) throws {}
            func removeSecret(_ account: String) throws {}
        }
        let account = SessionKind.kubeconfigAccount(UUID())
        let loaded = try KubernetesBrowser.loadConfig(account: account, keychain: Unavailable(),
                                                      lab: nil, config: config)
        #expect(loaded == config)
        #expect(throws: KeychainStore.AccessError.self) {
            try KubernetesBrowser.loadConfig(account: account, keychain: Unavailable(), lab: nil, config: nil)
        }
    }

    @Test func missingKubectlDoesNotMasqueradeAsInvalidConfig() async {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: KubernetesError.unavailable) {
            try await KubernetesClient.open(config: config, executable: missing)
        }
    }

    @Test @MainActor func kubectlRequiresExplicitSelectionAndHandlesMissingFiles() async throws {
        let name = "KubectlTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: file) }
        let external = file.appendingPathExtension("external")
        let fixture = try testKubectl()
        try await BlockingWork.run {
            try FileManager.default.copyItem(at: fixture.resolvingSymlinksInPath(), to: external)
        }
        defer { try? FileManager.default.removeItem(at: external) }
        let system = external.path
        let manager = KubectlManager(defaults: defaults, candidates: [system])
        func settle(_ tool: KubectlManager) async throws {
            for _ in 0..<500 where tool.busy { try await Task.sleep(for: .milliseconds(20)) }
            try #require(!tool.busy)
        }
        manager.refresh()
        try await settle(manager)
        #expect(manager.installations.contains { $0.path == system })
        #expect(!manager.ready)
        #expect(manager.path == nil)
        manager.useSystem(system)
        try await settle(manager)
        try #require(manager.ready)
        #expect(manager.source == .system)
        #expect(manager.installedVersion != nil)
        manager.useCustom(file.path)
        try await settle(manager)
        #expect(manager.source == .system)
        #expect(manager.error != nil)
        let restored = KubectlManager(defaults: defaults, candidates: [system])
        restored.refresh()
        try await settle(restored)
        #expect(restored.ready)
        #expect(restored.source == .system)
        restored.useCustom(system)
        try await settle(restored)
        #expect(restored.source == .custom)
        #expect(restored.ready)
        try FileManager.default.removeItem(at: external)
        restored.refresh()
        try await settle(restored)
        #expect(!restored.ready)
        #expect(restored.error != nil)
    }

    @Test func kubectlDiscoveryGroupsAliasesAndPreservesSavedPath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("kubectl")
        let alias = directory.appendingPathComponent("alias")
        let other = directory.appendingPathComponent("other")
        let missing = directory.appendingPathComponent("missing")
        for file in [binary, other] {
            try Data().write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: binary)
        let paths = [alias.path, missing.path, other.path, binary.path]
        let detected = KubectlManager.discover(paths, preferred: "")
        #expect(detected.map(\.path) == [binary.path, other.path])
        #expect(KubectlManager.discover(paths, preferred: alias.path).map(\.path) == [alias.path, other.path])
    }

    @Test @MainActor func obsoleteManagedChoiceRequiresLocalConfirmation() async throws {
        let name = "KubectlTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["source": "managed", "path": "/usr/bin/true"], forKey: "kubectl.selection")
        let manager = KubectlManager(defaults: defaults, candidates: [])
        manager.refresh()
        for _ in 0..<100 where manager.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!manager.busy)
        #expect(manager.path == nil)
        #expect(manager.installations.isEmpty)
        #expect(!manager.ready)
        #expect(manager.error == nil)
    }

    @Test func workspaceCleanupSkipsActiveAndUnrelatedDirectories() throws {
        let manager = FileManager.default
        let parent = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: parent) }
        func directory(_ name: String) throws -> URL {
            let url = parent.appendingPathComponent(name)
            try manager.createDirectory(at: url, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            return url
        }
        let active = try directory("termstead-kube-" + UUID().uuidString)
        let abandoned = try directory("termstead-kube-" + UUID().uuidString)
        let unrelated = try directory("termstead-kube-other")
        let fd = Darwin.open(active.path, O_RDONLY | O_DIRECTORY)
        try #require(fd >= 0)
        defer { Darwin.close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        KubernetesClient.cleanOrphanedWorkspaces(in: parent)
        #expect(manager.fileExists(atPath: active.path))
        #expect(!manager.fileExists(atPath: abandoned.path))
        #expect(manager.fileExists(atPath: unrelated.path))
    }

    @Test func rotatedSecretsInvalidateTheDisplayedValues() throws {
        func secret(_ version: Int) throws -> KubernetesResource {
            let data = Data("""
            {"items":[{"metadata":{"name":"settings","namespace":"tools","uid":"secret-1",
            "resourceVersion":"\(version)"},"type":"Opaque","data":{"key":"YQ=="}}]}
            """.utf8)
            return try #require(KubernetesResource.parseList(data, kind: .secrets).first)
        }
        let first = try secret(1)
        let second = try secret(2)
        #expect(first.id == second.id)
        #expect(first != second)
        #expect(second.resourceVersion == "2")
    }

    @Test func rbacNamesAreEncodedAsSinglePathSegments() throws {
        func resource(_ name: String, kind: KubernetesKind = .clusterRoles) throws -> KubernetesResource {
            let data = try JSONSerialization.data(withJSONObject: ["items": [["metadata": ["name": name]]]])
            return try #require(KubernetesResource.parseList(data, kind: kind).first)
        }
        for kind in [KubernetesKind.roles, .roleBindings, .clusterRoles, .clusterRoleBindings] {
            let role = try resource("system:discovery", kind: kind)
            #expect(try KubernetesClient.resourceNameSegment(role) == "system%3Adiscovery")
        }
        for name in [".", "..", "a/b", "a%2fb", "a\n"] {
            let role = try resource(name)
            #expect(throws: KubernetesError.invalidTarget) { try KubernetesClient.resourceNameSegment(role) }
        }
        let pod = try resource("system:discovery", kind: .pods)
        #expect(throws: KubernetesError.invalidTarget) { try KubernetesClient.resourceNameSegment(pod) }
    }

    @Test func kubeconfigReaderBoundsFileSizeAndRejectsDirectories() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("config")
        try Data(config.utf8).write(to: file)
        #expect(try KubeconfigPreview.readFile(file) == config)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(KubernetesClient.kubeconfigLimit + 1))
        try handle.close()
        #expect(throws: KubernetesError.tooLarge) { try KubeconfigPreview.readFile(file) }
        #expect(throws: CocoaError.self) { try KubeconfigPreview.readFile(folder) }
    }

    @Test func shellAndForwardTargetsRejectReplacedResources() throws {
        for kind in [KubernetesKind.pods, .services] {
            let data = Data(#"{"items":[{"metadata":{"name":"api","namespace":"tools","uid":"old"}}]}"#.utf8)
            let resource = try #require(KubernetesResource.parseList(data, kind: kind).first)
            try resource.validateTargetIdentity(Data(#"{"metadata":{"name":"api","namespace":"tools","uid":"old"}}"#.utf8))
            let replacement = Data(#"{"metadata":{"name":"api","namespace":"tools","uid":"new"}}"#.utf8)
            let expected: KubernetesError = kind == .pods ? .replacedPod : .replacedResource
            #expect(throws: expected) { try resource.validateTargetIdentity(replacement) }
        }
    }

    @Test func secretInventoryDoesNotExposePayloads() throws {
        let data = Data("""
        {"items":[{"kind":"Secret","apiVersion":"v1","metadata":{"name":"settings","namespace":"tools",
          "uid":"a","resourceVersion":"1","annotations":{"note":"private"}},"type":"Opaque",
          "data":{"hidden-key":"cHJpdmF0ZQ=="}}]}
        """.utf8)
        let secret = try #require(KubernetesResource.parseList(data, kind: .secrets).first)
        #expect(secret.status == "Opaque")
        #expect(secret.detail == "1 key")
        #expect(secret.annotationKeys == ["note"])
        #expect(!String(describing: secret).contains("hidden-key"))
        #expect(!String(describing: secret).contains("cHJpdmF0ZQ=="))
        let item = try #require(KubernetesResource.items(data).first)
        let response = try JSONSerialization.data(withJSONObject: item)
        #expect(try secret.secretValues(response) == ["hidden-key": "cHJpdmF0ZQ=="])
        var replaced = item
        replaced["metadata"] = ["name": "settings", "namespace": "tools", "uid": "b"]
        let replacement = try JSONSerialization.data(withJSONObject: replaced)
        #expect(throws: KubernetesError.replacedResource) { try secret.secretValues(replacement) }
        #expect(throws: KubernetesError.invalidTarget) { try secret.manifest(data) }
        #expect(throws: KubernetesError.manifestIdentity) { try secret.manifestUpdate(data, version: "1") }
    }

    @Test func nodeMaintenanceAndDiagnostics() throws {
        let nodes = Data(#"{"items":[{"metadata":{"name":"n","uid":"node","resourceVersion":"4"},"spec":{}}]}"#.utf8)
        let node = try #require(KubernetesResource.parseList(nodes, kind: .nodes).first)
        let body = try node.cordonPatch(true)
        #expect(!String(decoding: body, as: UTF8.self).contains(#"\/"#))
        let patch = try JSONSerialization.jsonObject(with: body) as? [[String: Any]]
        #expect(patch?.compactMap { $0["path"] as? String } ==
                ["/metadata/uid", "/metadata/resourceVersion", "/spec/unschedulable"])
        let pods = Data("""
        {"items":[
          {"metadata":{"namespace":"tools","name":"web","uid":"a","resourceVersion":"5",
           "ownerReferences":[{"kind":"ReplicaSet","uid":"rs","controller":true}]},
           "spec":{"nodeName":"n","containers":[{"resources":{"requests":{"cpu":"100m","memory":"1Gi"}}}],
             "initContainers":[{"resources":{"requests":{"cpu":"500m"}}}]}},
          {"metadata":{"namespace":"tools","name":"agent","ownerReferences":[{"kind":"DaemonSet","controller":true}]},
           "spec":{"nodeName":"n","containers":[{"resources":{"requests":{"cpu":"250m"}}}]}},
          {"metadata":{"namespace":"tools","name":"local","ownerReferences":[{"kind":"Job","uid":"j","controller":true}]},
           "spec":{"nodeName":"n","volumes":[{"emptyDir":{}}]}},
          {"metadata":{"namespace":"tools","name":"other"},"spec":{"nodeName":"other"}}
        ]}
        """.utf8)
        let plan = try KubernetesDrainPlan(node: node, pods: pods)
        #expect(plan.evictions == ["tools/web"])
        #expect(plan.skipped.count == 1)
        #expect(plan.blockers.count == 1)
        #expect(!plan.canDrain)
        let events = Data(#"{"items":[{"involvedObject":{"uid":"node"},"reason":"Ready"},{"involvedObject":{"uid":"old"}}]}"#.utf8)
        let diagnostics = KubernetesNodeDiagnostics(node: node, pods: pods, events: events)
        #expect(diagnostics.allocations?["cpu"]?.requests == 0.75)
        #expect(diagnostics.allocations?["memory"]?.requests == 1073741824)
        #expect(diagnostics.allocations?["cpu"]?.limits == nil)
        #expect(diagnostics.events?.map(\.label) == ["Ready"])
    }

    @Test func rollbackUsesOnlyTheVerifiedPreviousTemplate() throws {
        let deployment = """
        {"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"web","namespace":"tools","uid":"d",
          "resourceVersion":"4","annotations":{"deployment.kubernetes.io/revision":"2"}},
          "spec":{"replicas":3,"template":{"spec":{"containers":[{"image":"web:2"}]}}}}
        """
        let previous = """
        {"apiVersion":"apps/v1","kind":"ReplicaSet","metadata":{"name":"old","namespace":"tools","uid":"rs",
          "resourceVersion":"7","annotations":{"deployment.kubernetes.io/revision":"1"},
          "ownerReferences":[{"kind":"Deployment","name":"web","uid":"d","controller":true}]},
          "spec":{"template":{"metadata":{"labels":{"pod-template-hash":"abc","app":"web"}},
          "spec":{"containers":[{"image":"web:1"}]}}}}
        """
        func row(_ value: String, kind: KubernetesKind) throws -> KubernetesResource {
            try #require(KubernetesResource.parseList(Data(("{\"items\":[" + value + "]}").utf8), kind: kind).first)
        }
        let current = try row(deployment, kind: .deployments)
        let revision = try row(previous, kind: .replicaSets)
        let patch = try current.rollbackPatch(to: revision, source: Data(previous.utf8))
        let text = String(decoding: patch, as: UTF8.self)
        #expect(text.contains("web:1"))
        #expect(!text.contains(#"\/"#))
        #expect(!text.contains("pod-template-hash"))
        #expect(!text.contains("replicas"))
        let stale = Data(previous.replacingOccurrences(of: "\"7\"", with: "\"8\"").utf8)
        #expect(throws: KubernetesError.updateRejected) { try current.rollbackPatch(to: revision, source: stale) }
    }

    @Test func manifestEditingPreservesValuesAndPinsIdentity() throws {
        let data = Data("""
        {"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"settings","namespace":"tools",
          "uid":"a","resourceVersion":"123","managedFields":[]},"data":{"key":"hidden","managedFields":"custom"},"status":{}}
        """.utf8)
        let list = Data(("{\"items\":[" + String(decoding: data, as: UTF8.self) + "]}").utf8)
        let resource = try #require(KubernetesResource.parseList(list, kind: .configMaps).first)
        let document = try resource.manifest(data)
        #expect(!document.preview.contains("hidden"))
        #expect(document.editable?.contains("hidden") == true)
        #expect(document.editable?.contains("managedFields: custom") == true)
        #expect(document.editable?.contains("managedFields: []") == false)
        let body = try resource.manifestUpdate(data, version: "123")
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        #expect(object?["data"] as? [String: String] == ["key": "hidden", "managedFields": "custom"])
        #expect(object?["status"] == nil)
        #expect(throws: KubernetesError.manifestIdentity) { try resource.manifestUpdate(data, version: "124") }
        let changed = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "tools", with: "other").utf8)
        #expect(throws: KubernetesError.manifestIdentity) { try resource.manifestUpdate(changed, version: "123") }
    }

    @Test func sidebarCoversEveryResourceOnce() {
        let kinds = KubernetesKind.groups.flatMap(\.kinds)
        #expect(Set(kinds) == Set(KubernetesKind.allCases))
        #expect(kinds.count == KubernetesKind.allCases.count)
        #expect(!KubernetesKind.persistentVolumes.namespaced)
        #expect(KubernetesKind.resourceQuotas.namespaced)
    }

    @Test func resourceLinksRespectKindAndScope() throws {
        func target(_ kind: KubernetesKind, _ fields: String) throws -> KubernetesResource.Owner? {
            let data = Data("""
            {"items":[{"metadata":{"namespace":"tools","name":"source"},\(fields)}]}
            """.utf8)
            return try KubernetesResource.parseList(data, kind: kind).first?.reference
        }
        let hpa = #""spec":{"scaleTargetRef":{"apiVersion":"apps/v1","kind":"Deployment","name":"web"}}"#
        #expect(try target(.horizontalPodAutoscalers, hpa) == .init(kind: .deployments, name: "web", uid: nil))
        #expect(try target(.horizontalPodAutoscalers, hpa.replacingOccurrences(of: "apps/v1", with: "custom/v1")) == nil)
        #expect(try target(.persistentVolumeClaims, #""spec":{"volumeName":"pv-db"}"#)
                == .init(kind: .persistentVolumes, name: "pv-db", uid: nil))
        #expect(try target(.persistentVolumeClaims, #""spec":{"volumeName":""}"#) == nil)
        let role = #""roleRef":{"kind":"Role","name":"reader"}"#
        #expect(try target(.roleBindings, role) == .init(kind: .roles, name: "reader", uid: nil))
        #expect(try target(.clusterRoleBindings, role) == nil)
        let clusterRole = #""roleRef":{"kind":"ClusterRole","name":"reader"}"#
        for kind in [KubernetesKind.roleBindings, .clusterRoleBindings] {
            #expect(try target(kind, clusterRole) == .init(kind: .clusterRoles, name: "reader", uid: nil))
        }
    }

    @Test func podDeletionRequiresServerIdentity() throws {
        let data = Data("""
        {"items":[{"metadata":{"namespace":"tools","name":"worker","uid":"original"}},
                  {"metadata":{"namespace":"tools","name":"unknown"}},
                  {"metadata":{"namespace":"tools","name":"closing","uid":"closing","deletionTimestamp":"now"}}]}
        """.utf8)
        let pods = try KubernetesResource.parseList(data, kind: .pods)
        let pod = try #require(pods.first { $0.name == "worker" })
        let options = try JSONSerialization.jsonObject(with: pod.podDeletionOptions()) as? [String: Any]
        #expect(options?["kind"] as? String == "DeleteOptions")
        #expect(options?["preconditions"] as? [String: String] == ["uid": "original"])
        for other in pods where other.name != pod.name {
            #expect(throws: KubernetesError.invalidTarget) { try other.podDeletionOptions() }
        }
    }

    @Test func resourceQuotaShowsUsageAgainstLimits() throws {
        let data = Data("""
        {"items":[{"metadata":{"namespace":"tools","name":"budget"},
                   "spec":{"hard":{"pods":"100"}},"status":{"used":{"pods":"17"}}}]}
        """.utf8)
        let quota = try #require(KubernetesResource.parseList(data, kind: .resourceQuotas).first)
        #expect(quota.details == [.init(label: "pods", value: "17 / 100")])
    }

    private let config = """
    apiVersion: v1
    kind: Config
    clusters:
    - name: north
      cluster: {server: https://north.invalid}
    - name: south
      cluster: {server: https://south.invalid}
    users:
    - name: viewer
      user: {token: disposable-test-token}
    contexts:
    - name: default-north
      context: {cluster: north, user: viewer, namespace: ""}
    - name: --south
      context: {cluster: south, user: viewer, namespace: tools}
    current-context: --south
    """

    private let pods = Data("""
    {"items":[
      {"metadata":{"name":"api","namespace":"tools","uid":"p1"},
       "spec":{"containers":[{"name":"web","ports":[{"containerPort":8080},{"containerPort":53,"protocol":"UDP"}]},
                             {"name":"metrics","ports":[{"containerPort":9090},{"containerPort":8080}]}]},
       "status":{"phase":"Running","containerStatuses":[{"ready":true,"restartCount":0},
          {"ready":false,"restartCount":3,"state":{"waiting":{"reason":"CrashLoopBackOff"}}}]}},
      {"metadata":{"name":"api","namespace":"default","uid":"p2"},"spec":{"containers":[{"name":"web"}]}}
    ]}
    """.utf8)

    @Test func labShellTreatsInputAsLiteralText() async throws {
        let client = try await KubernetesClient.open(config: config, isLab: true, executable: testKubectl())
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let shell = try client.shell(pod: pod, context: "--south", container: "metrics")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell.executable)
        process.arguments = shell.arguments
        process.environment = shell.environment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data("hostname\necho $HOME\nls /\nexit\n".utf8))
        try input.fileHandleForWriting.close()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(result.contains("tools/api · metrics"))
        #expect(result.contains("api:/app$ api\n"))
        #expect(result.contains("$HOME\n"))
        #expect(result.contains("Unsupported in the simulator"))
    }

    @Test func localValidationPreservesContextSelectionAndProtectsCredentials() async throws {
        let client = try await KubernetesClient.open(config: config, executable: testKubectl())
        #expect(client.currentContext == "--south")
        #expect(client.contexts.first { $0.name == "default-north" }?.namespace == "default")
        #expect(client.contexts.first { $0.name == "--south" }?.server == "https://south.invalid")
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let shell = try client.shell(pod: pod, context: "--south", container: "metrics")
        #expect(shell.arguments.contains("--context=--south"))
        #expect(shell.arguments.contains("--namespace=tools"))
        #expect(shell.arguments.contains("--container=metrics"))
        #expect(shell.arguments.suffix(2) == ["--", "/bin/sh"])
        #expect(!shell.arguments.contains { $0.contains("disposable-test-token") })
        #expect(!shell.environment.values.contains { $0.contains("disposable-test-token") })
        let directory = try #require(shell.environment["HOME"])
        let folder = try FileManager.default.attributesOfItem(atPath: directory)
        let file = try FileManager.default.attributesOfItem(atPath: directory + "/config")
        #expect(folder[.posixPermissions] as? Int == 0o700)
        #expect(file[.posixPermissions] as? Int == 0o600)
        #expect(throws: KubernetesError.invalidTarget) {
            try client.shell(pod: pod, context: "--south", container: "--other")
        }
        let forward = try client.portForward(resource: pod, context: "--south", localPort: 8040, remotePort: 8080)
        #expect(forward.arguments.contains("--address=127.0.0.1"))
        #expect(forward.arguments.suffix(2) == ["pods/api", "8040:8080"])
        #expect(throws: KubernetesError.invalidPort) {
            try client.portForward(resource: pod, context: "--south", localPort: 65536, remotePort: 80)
        }
    }

    @Test func rejectsPluginsAndFileReferencesBeforeConnecting() async throws {
        for field in ["tokenFile: ./token", "client-certificate: /tmp/cert", "client-key: ./key"] {
            let unsafe = config.replacingOccurrences(of: "token: disposable-test-token", with: field)
            await #expect(throws: KubernetesError.externalFiles) { try await KubernetesClient.open(config: unsafe, executable: testKubectl()) }
        }
        let exec = "exec: {apiVersion: client.authentication.k8s.io/v1beta1, command: /usr/bin/false}"
        for field in [exec, "auth-provider: {name: oidc}"] {
            let unsafe = config.replacingOccurrences(of: "token: disposable-test-token", with: field)
            await #expect(throws: KubernetesError.plugins) { try await KubernetesClient.open(config: unsafe, executable: testKubectl()) }
        }
        let ca = config.replacingOccurrences(of: "https://north.invalid", with: "https://north.invalid, certificate-authority: ca.crt")
        await #expect(throws: KubernetesError.externalFiles) { try await KubernetesClient.open(config: ca, executable: testKubectl()) }
        let insecure = config.replacingOccurrences(of: "https://north.invalid", with: "http://north.invalid")
        await #expect(throws: KubernetesError.insecureServer) { try await KubernetesClient.open(config: insecure, executable: testKubectl()) }
    }

    @Test func closingClientStopsQuietProcessesAndRejectsLateStarts() async throws {
        let client = try await KubernetesClient.open(config: config, isLab: true, executable: testKubectl())
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let command = try client.shell(pod: pod, context: client.currentContext, container: "web")
        let process = Process()
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try command.start(process)
        defer { try? input.fileHandleForWriting.close() }
        client.close()
        for _ in 0..<100 where process.isRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!process.isRunning)
        #expect(throws: CancellationError.self) { try command.start(Process()) }
        let directory = try #require(command.environment["HOME"])
        #expect(!FileManager.default.fileExists(atPath: directory))
    }

    @Test @MainActor func closingBrowserPreservesOpenShellUntilItsTabCloses() async throws {
        let client = try await KubernetesClient.open(config: config, isLab: true, executable: testKubectl())
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let command = try client.shell(pod: pod, context: client.currentContext, container: "web")
        let directory = try #require(command.environment["HOME"])
        let tab = Connection(sessionID: nil, title: "Shell", address: "", keyDescription: "", kind: .ssh)
        tab.startKubernetesShell(command)
        client.close()
        #expect(FileManager.default.fileExists(atPath: directory + "/config"))
        tab.close()
        #expect(!FileManager.default.fileExists(atPath: directory))
        await #expect(throws: CancellationError.self) {
            try await client.namespaces(context: client.currentContext)
        }
    }

    @Test func logsIncludeInitAndEphemeralContainersWithoutChangingShellTargets() async throws {
        let data = Data("""
        {"items":[{"metadata":{"name":"api","namespace":"tools","uid":"p1"},
        "spec":{"containers":[{"name":"web"}],"initContainers":[{"name":"setup"}],
                "ephemeralContainers":[{"name":"debug"}]}}]}
        """.utf8)
        let pod = try #require(KubernetesResource.parseList(data, kind: .pods).first)
        let client = try await KubernetesClient.open(config: config, executable: testKubectl())
        #expect(pod.containers == ["web"])
        for name in ["setup", "debug"] {
            for follow in [true, false] {
                let path = try client.logPath(pod: pod, container: name, follow: follow)
                #expect(path.hasSuffix("&container=" + name))
            }
            #expect(throws: KubernetesError.invalidTarget) {
                try client.shell(pod: pod, context: client.currentContext, container: name)
            }
        }
        #expect(throws: KubernetesError.invalidTarget) {
            try client.logPath(pod: pod, container: "other", follow: false)
        }
    }

    @Test func podIdentityAndDetailsAreNamespaceAware() throws {
        let list = try KubernetesResource.parseList(pods, kind: .pods)
        #expect(list.map(\.id) == ["p2", "p1"])
        let pod = try #require(list.last)
        #expect(pod.status == "CrashLoopBackOff")
        #expect(pod.containers == ["web", "metrics"])
        #expect(pod.ports == [8080, 9090])
        #expect(pod.detail == "1/2 ready · 3 restarts")
        #expect(pod.ready == "1/2")
        #expect(pod.restarts == "3")
        #expect(pod.cpu.isEmpty && pod.memory.isEmpty)
    }

    @Test func liveLogsReportOverflowInsteadOfSilentlyDroppingLines() throws {
        let pair = AsyncThrowingStream<String, any Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        try KubernetesCommand.enqueueLog("first", into: pair.continuation)
        #expect(throws: KubernetesError.logOverflow) {
            try KubernetesCommand.enqueueLog("second", into: pair.continuation)
        }
        pair.continuation.finish()
    }

    @Test @MainActor func escapeKeepsTheLastInspectedPodHighlighted() throws {
        let rows = try KubernetesResource.parseList(pods, kind: .pods)
        let browser = KubernetesBrowser()
        let previous = KubernetesLogTab(pod: rows[0], container: nil, previousOnly: false)
        browser.activeLog = previous
        browser.selected = rows[1]
        #expect(browser.dismissTopPanel())
        #expect(browser.selected == nil)
        #expect(browser.highlightedResourceID == rows[1].id)
        browser.activeLog = previous
        #expect(browser.highlightedResourceID == rows[0].id)
    }

    @Test func logRefreshRejectsReplacedPodWithSameName() throws {
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let original = Data(#"{"metadata":{"namespace":"tools","name":"api","uid":"p1"}}"#.utf8)
        try pod.validateLogIdentity(original)
        let replacement = Data(#"{"metadata":{"namespace":"tools","name":"api","uid":"new"}}"#.utf8)
        #expect(throws: KubernetesError.replacedPod) { try pod.validateLogIdentity(replacement) }
    }

    @Test func logStreamsExplainUnscheduledAndWaitingPods() throws {
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let unscheduled = Data(#"{"metadata":{"namespace":"tools","name":"api","uid":"p1"},"status":{"phase":"Pending"}}"#.utf8)
        #expect(throws: KubernetesError.podUnscheduled) { try pod.validateLogIdentity(unscheduled, container: "web") }
        let waiting = Data("""
        {"metadata":{"namespace":"tools","name":"api","uid":"p1"},"spec":{"nodeName":"node"},
         "status":{"phase":"Pending","containerStatuses":[{"name":"web","state":{"waiting":{}}}]}}
        """.utf8)
        #expect(throws: KubernetesError.containerWaiting) { try pod.validateLogIdentity(waiting, container: "web") }
        #expect(KubernetesError.requestError("Error from server (ServiceUnavailable)") == .serverUnavailable)
        #expect(KubernetesError.requestError("unable to retrieve container logs") == .logsUnavailable)
    }

    @Test func logStreamsStopOnlyForFinishedTargets() throws {
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        func finished(_ phase: String, policy: String, exit: Int) throws -> Bool {
            let data = Data("""
            {"metadata":{"namespace":"tools","name":"api","uid":"p1"},
             "spec":{"restartPolicy":"\(policy)"},
             "status":{"phase":"\(phase)","containerStatuses":[
                {"name":"metrics","state":{"running":{}}},
                {"name":"web","state":{"terminated":{"exitCode":\(exit)}}}
             ]}}
            """.utf8)
            return try pod.validateLogIdentity(data, container: "web")
        }
        #expect(try finished("Failed", policy: "Never", exit: 1))
        #expect(try finished("Succeeded", policy: "OnFailure", exit: 0))
        #expect(try finished("Running", policy: "Never", exit: 1))
        #expect(try finished("Running", policy: "OnFailure", exit: 0))
        #expect(try !finished("Running", policy: "OnFailure", exit: 1))
        #expect(try !finished("Running", policy: "Always", exit: 0))
    }

    @Test func liveLogsPreserveUTF8AcrossReadBoundaries() {
        let text = "Логи · 日本語 🐳\n"
        var decoder = KubernetesLogDecoder()
        var result = ""
        for byte in text.utf8 { result += decoder.decode(Data([byte])) }
        result += decoder.finish()
        #expect(result == text)
    }

    @Test func warningLinksOnlyToTheOriginalPodInItsNamespace() throws {
        let events = Data("""
        {"items":[{"metadata":{"name":"api.1","namespace":"tools"},"type":"Warning",
        "involvedObject":{"kind":"Pod","name":"api","uid":"p1"}}]}
        """.utf8)
        let warning = try #require(KubernetesResource.warnings(events).first)
        let target = try #require(warning.podTarget)
        let list = try KubernetesResource.parseList(pods, kind: .pods)
        #expect(list.filter(target.matches).map(\.id) == ["p1"])
        let replaced = KubernetesResource.PodTarget(namespace: "tools", name: "api", uid: "old")
        #expect(!list.contains(where: replaced.matches))
    }

    @Test func podListSumsContainerUsageWithinEachNamespace() throws {
        let metrics = Data("""
        {"items":[
          {"metadata":{"name":"api","namespace":"default","uid":"p2"},
           "containers":[{"usage":{"cpu":"1","memory":"1Gi"}}]},
          {"metadata":{"name":"api","namespace":"tools"},
           "containers":[{"usage":{"cpu":"12000000n","memory":"10240Ki"}},{"usage":{"cpu":"30m","memory":"76Mi"}}]}
        ]}
        """.utf8)
        let list = try KubernetesResource.parseList(pods, kind: .pods, metrics: metrics)
        #expect(list.map(\.cpu) == ["1000m", "42m"])
        #expect(list.map(\.memory) == ["1024Mi", "86Mi"])
        let data = Data("""
        {"items":[{"metadata":{"name":"web","namespace":"tools","ownerReferences":[
          {"kind":"ReplicaSet","name":"web-1","controller":true}]},
          "spec":{"nodeName":"node-01"},"status":{"qosClass":"Burstable"}}]}
        """.utf8)
        let row = try #require(KubernetesResource.parseList(data, kind: .pods, metrics: Data()).first)
        #expect(row.node == "node-01")
        #expect(row.qos == "Burstable")
        #expect(row.controller == "ReplicaSet/web-1")
        #expect(row.cpu.isEmpty && row.memory.isEmpty)
        for column in [KubernetesColumn.cpu, .memory] {
            #expect(column.sorted([row] + list, ascending: true).map(\.name) == ["api", "api", "web"])
            #expect(column.sorted([row] + list, ascending: true).map(\.namespace) == ["tools", "default", "tools"])
            #expect(column.sorted([row] + list, ascending: false).map(\.namespace) == ["default", "tools", "tools"])
        }
    }

    @Test func podInspectorMatchesStatusesByNameAndProtectsInlineValues() throws {
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let data = Data("""
        {
          "metadata":{"name":"api","namespace":"tools","uid":"p1","labels":{"tier":"api","app":"web"},
                      "annotations":{"last-applied":"inline-sensitive-value"}},
          "spec":{
            "nodeSelector":{"zone":"west"},
            "initContainers":[{"name":"init","image":"init:v1"}],
            "ephemeralContainers":[{"name":"debug","targetContainerName":"web"}],
            "containers":[{"name":"web","ports":[{"containerPort":53,"protocol":"UDP"}],
                           "resources":{"requests":{"cpu":"100m"},"limits":{"memory":"512Mi"}},
                           "env":[{"name":"API_KEY","value":"inline-sensitive-value"},
                                  {"name":"PASSWORD","valueFrom":{"secretKeyRef":{"name":"db","key":"pass"}}}],
                           "volumeMounts":[{"name":"cache","mountPath":"/data","readOnly":true}]},
                          {"name":"metrics"}],
            "volumes":[{"name":"cache","persistentVolumeClaim":{"claimName":"data"}}]
          },
          "status":{
            "podIPs":[{"ip":"10.1.1.2"},{"ip":"fd00::2"}],
            "conditions":[{"type":"Ready","status":"False","reason":"ContainersNotReady"}],
            "initContainerStatuses":[{"name":"init","state":{"terminated":{"exitCode":0}}}],
            "ephemeralContainerStatuses":[{"name":"debug","state":{"running":{}}}],
            "containerStatuses":[{"name":"metrics","state":{"running":{}}},
                                 {"name":"web","state":{"waiting":{"reason":"CrashLoopBackOff"}},
                                  "lastState":{"terminated":{"reason":"OOMKilled","exitCode":137,"finishedAt":"2026-01-01T10:00:00Z"}}}]
          }
        }
        """.utf8)
        let details = try KubernetesPodDetails(pod: pod, data: data)
        #expect(details.failures == [.init(id: "web", reason: "OOMKilled", exitCode: "137",
                                          finishedAt: "2026-01-01T10:00:00Z", previous: true)])
        func value(_ section: String, _ label: String) -> String? {
            details.sections.first { $0.id == section }?.rows.first { $0.label == label }?.value
        }
        #expect(details.labels == ["app": "web", "tier": "api"])
        #expect(value("status", "Pod IPs") == "10.1.1.2, fd00::2")
        #expect(value("conditions", "Ready") == "False · ContainersNotReady")
        #expect(value("scheduling", "Node selector") == "zone=west")
        #expect(value("init/init", "State") == "Terminated · exit 0")
        #expect(value("ephemeral/debug", "State") == "Running")
        #expect(value("container/web", "State") == "Waiting · CrashLoopBackOff")
        #expect(value("container/web", "Last state") == "Terminated · OOMKilled · exit 137 · finished 2026-01-01T10:00:00Z")
        #expect(value("container/web", "Requests") == "cpu=100m")
        #expect(value("container/web", "Limits") == "memory=512Mi")
        #expect(value("container/web", "Port") == "53/UDP")
        #expect(value("container/web", "Mount") == "/data · cache · read-only")
        #expect(value("container/web", "Secret") == "db · pass")
        #expect(value("volumes", "cache") == "persistentVolumeClaim · data")
        #expect(value("events", "Events") == "Unavailable")
        #expect(!details.sections.flatMap(\.rows).contains { $0.value.contains("inline-sensitive-value") })
    }

    @Test func podDetailsRejectReplacementsAndScopeSupplementaryData() throws {
        let pod = try #require(KubernetesResource.parseList(pods, kind: .pods).last)
        let item = #"{"metadata":{"name":"api","namespace":"tools","uid":"p1"}}"#
        let replaced = Data(item.replacingOccurrences(of: "p1", with: "p3").utf8)
        #expect(throws: KubernetesError.replacedPod) { try KubernetesPodDetails(pod: pod, data: replaced) }
        let events = Data("""
        {"items":[{"involvedObject":{"uid":"p3"},"reason":"OtherPod"},
                  {"involvedObject":{"uid":"p1"},"reason":"BackOff","type":"Warning","series":{"count":3}}]}
        """.utf8)
        let metrics = """
        {"metadata":{"name":"api","namespace":"tools"},
         "containers":[{"name":"web","usage":{"cpu":"42m","memory":"86Mi"}}]}
        """
        let data = Data(item.utf8)
        let details = try KubernetesPodDetails(pod: pod, data: data, events: events, metrics: Data(metrics.utf8))
        let eventRows = try #require(details.sections.first { $0.id == "events" }?.rows)
        #expect(eventRows.map(\.label) == ["BackOff"])
        #expect(eventRows.first?.value == "Warning · ×3")
        #expect(details.sections.first { $0.id == "metrics" }?.rows.first?.value == "CPU 42m · Memory 86Mi")
        let unrelated = Data(metrics.replacingOccurrences(of: "tools", with: "default").utf8)
        let partial = try KubernetesPodDetails(pod: pod, data: data, events: Data(), metrics: unrelated)
        #expect(!partial.sections.contains { $0.id == "metrics" })
    }

    @Test func unhealthyPodsMatchDashboardAndPreserveOwnerIdentity() throws {
        let data = Data("""
        {"items":[
          {"metadata":{"name":"done","namespace":"tools"},"status":{"phase":"Succeeded"}},
          {"metadata":{"name":"old","namespace":"tools","deletionTimestamp":"2026-01-01T00:00:00Z"},
           "status":{"phase":"Running","conditions":[{"type":"Ready","status":"True"}]}},
          {"metadata":{"name":"api","namespace":"default","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-4","uid":"rs-4","controller":true}]},
           "spec":{"nodeName":"node-a"},"status":{"phase":"Pending"}}
        ]}
        """.utf8)
        let rows = try KubernetesResource.parseList(data, kind: .pods)
        let dashboard = KubernetesDashboard(nodes: nil, metrics: nil, pods: data, events: nil, workloads: [:])
        #expect(rows.filter(\.isUnhealthy).map(\.name) == ["api", "old"])
        #expect(dashboard.pods?.unhealthy == rows.filter(\.isUnhealthy).count)
        let api = try #require(rows.first { $0.name == "api" })
        #expect(api.owner?.kind == .replicaSets)
        #expect(api.owner?.uid == "rs-4")
        #expect(api.node == "node-a")
    }

    @Test func workloadLinksFollowOnlyCurrentControllersAcrossRolloutRevisions() async throws {
        let data = Data(#"{"items":[{"metadata":{"name":"api","namespace":"tools","uid":"d1"}}]}"#.utf8)
        let deployment = try #require(KubernetesResource.parseList(data, kind: .deployments).first)
        let sets = Data("""
        {"items":[
          {"metadata":{"name":"api-1","namespace":"tools","uid":"r1","ownerReferences":[
            {"kind":"Deployment","name":"api","uid":"d1","controller":true}]}},
          {"metadata":{"name":"api-2","namespace":"tools","uid":"r2","ownerReferences":[
            {"kind":"Deployment","name":"api","uid":"d1","controller":true}]}},
          {"metadata":{"name":"api-3","namespace":"tools","uid":"r3","ownerReferences":[
            {"kind":"Deployment","name":"api","uid":"old","controller":true}]}},
          {"metadata":{"name":"api-4","namespace":"default","uid":"r4","ownerReferences":[
            {"kind":"Deployment","name":"api","uid":"d1","controller":true}]}}
        ]}
        """.utf8)
        let pods = Data("""
        {"items":[
          {"metadata":{"name":"a","namespace":"tools","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-1","uid":"r1","controller":true}]}},
          {"metadata":{"name":"b","namespace":"tools","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-2","uid":"r2","controller":true}]}},
          {"metadata":{"name":"c","namespace":"tools","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-3","uid":"r3","controller":true}]}},
          {"metadata":{"name":"d","namespace":"default","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-1","uid":"r1","controller":true}]}},
          {"metadata":{"name":"e","namespace":"tools","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-1","uid":"old","controller":true}]}},
          {"metadata":{"name":"f","namespace":"tools","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-1","controller":true}]}},
          {"metadata":{"name":"g","namespace":"tools","ownerReferences":[
            {"kind":"ReplicaSet","name":"api-1","uid":"r1","controller":false}]}}
        ]}
        """.utf8)
        func load(_ kind: KubernetesKind, _ namespace: String) throws -> [KubernetesResource] {
            #expect(namespace == "tools")
            return try KubernetesResource.parseList(kind == .replicaSets ? sets : pods, kind: kind)
        }
        let revisions = try await deployment.relatedResources(kind: .replicaSets, load: load)
        #expect(revisions.map(\.id) == ["r1", "r2"])
        let allPods = try await deployment.relatedResources(kind: .pods, load: load)
        #expect(allPods.map(\.name) == ["a", "b"])
        let first = try #require(revisions.first)
        let firstPods = try await first.relatedResources(kind: .pods, load: load)
        #expect(firstPods.map(\.name) == ["a"])
    }

    @Test(arguments: [KubernetesKind.jobs, .cronJobs, .statefulSets, .daemonSets])
    func directControllerLinksRequireCurrentOwnerAndNamespace(_ kind: KubernetesKind) async throws {
        let data = Data(#"{"items":[{"metadata":{"name":"app","namespace":"tools","uid":"current"}}]}"#.utf8)
        let parent = try #require(KubernetesResource.parseList(data, kind: kind).first)
        let target: KubernetesKind = kind == .cronJobs ? .jobs : .pods
        let children = Data("""
        {"items":[
          {"metadata":{"name":"linked","namespace":"tools","ownerReferences":[
            {"kind":"\(kind.singularTitle)","name":"app","uid":"current","controller":true}]}},
          {"metadata":{"name":"old","namespace":"tools","ownerReferences":[
            {"kind":"\(kind.singularTitle)","name":"app","uid":"previous","controller":true}]}},
          {"metadata":{"name":"other","namespace":"default","ownerReferences":[
            {"kind":"\(kind.singularTitle)","name":"app","uid":"current","controller":true}]}}
        ]}
        """.utf8)
        let matches = try await parent.relatedResources(kind: target) { requested, namespace in
            #expect(requested == target)
            #expect(namespace == "tools")
            return try KubernetesResource.parseList(children, kind: requested)
        }
        #expect(matches.map(\.name) == ["linked"])
    }

    @Test func replicaAndDaemonColumnsUseTheirOwnCountersAndSortNumerically() throws {
        #expect(KubernetesKind.allCases.filter(\.isController) == [
            .deployments, .replicaSets, .statefulSets, .daemonSets, .jobs, .cronJobs
        ])
        let data = Data("""
        {"items":[
          {"metadata":{"name":"a"},"spec":{"replicas":12,"template":{"spec":{"containers":[{"name":"web"},{"name":"proxy"}]}}},
           "status":{"readyReplicas":10,"availableReplicas":9,"updatedReplicas":11}},
          {"metadata":{"name":"b"},"spec":{"replicas":2},
           "status":{"readyReplicas":2,"availableReplicas":2,"updatedReplicas":2}}
        ]}
        """.utf8)
        for kind in [KubernetesKind.deployments, .statefulSets, .replicaSets] {
            let rows = try KubernetesResource.parseList(data, kind: kind)
            let row = try #require(rows.first)
            #expect(row.containers == ["web", "proxy"])
            #expect(row.controllerValue(.desired) == "12")
            #expect(row.controllerValue(.available) == "9")
            #expect(row.controllerValue(.updated) == (kind == .replicaSets ? "" : "11"))
            #expect(rows.map(\.controllerHealth) == [.warning, .healthy])
            #expect(KubernetesColumn.ready.sorted(rows, ascending: true).map(\.name) == ["b", "a"])
        }
        let daemons = Data("""
        {"items":[{"metadata":{"name":"agent"},"status":{"desiredNumberScheduled":4,"numberReady":3,
          "updatedNumberScheduled":2,"numberAvailable":1}}]}
        """.utf8)
        let daemon = try #require(KubernetesResource.parseList(daemons, kind: .daemonSets).first)
        let columns: [KubernetesColumn] = [.desired, .ready, .updated, .available]
        #expect(columns.map(daemon.controllerValue) == ["4", "3", "2", "1"])
    }

    @Test func jobCountersDistinguishRetriesAndCronJobsSortByActualLastSchedule() throws {
        let data = Data("""
        {"items":[
          {"metadata":{"name":"failed"},"status":{"conditions":[{"type":"Failed","status":"True"}]}},
          {"metadata":{"name":"retry"},"spec":{"completions":12},"status":{"active":1,"succeeded":10,"failed":2}},
          {"metadata":{"name":"success"},"status":{"failed":1,"conditions":[{"type":"Complete","status":"True"}]}}
        ]}
        """.utf8)
        let jobs = try KubernetesResource.parseList(data, kind: .jobs)
        #expect(jobs.map(\.controllerHealth) == [.failed, .warning, .healthy])
        let retry = try #require(jobs.first { $0.name == "retry" })
        let columns: [KubernetesColumn] = [.desired, .succeeded, .failed, .active]
        #expect(columns.map(retry.controllerValue) == ["12", "10", "2", "1"])
        let schedules = Data("""
        {"items":[
          {"metadata":{"name":"a"},"spec":{"schedule":"0 3 * * *",
             "jobTemplate":{"spec":{"template":{"spec":{"containers":[{"name":"backup"}]}}}}},
           "status":{"active":[{"name":"backup-1"}],"lastScheduleTime":"2026-01-02T03:00:00.500Z"}},
          {"metadata":{"name":"b"},"status":{"lastScheduleTime":"2026-01-02T03:00:00Z"}},
          {"metadata":{"name":"c"},"spec":{"suspend":true}}
        ]}
        """.utf8)
        let rows = try KubernetesResource.parseList(schedules, kind: .cronJobs)
        let cron = try #require(rows.first)
        #expect(cron.containers == ["backup"])
        #expect(cron.controllerValue(.schedule) == "0 3 * * *")
        #expect(cron.controllerValue(.active) == "1")
        #expect(!cron.controllerValue(.lastRun).isEmpty)
        #expect(rows.last?.controllerHealth == .neutral)
        #expect(KubernetesColumn.lastRun.sorted(rows, ascending: true).map(\.name) == ["b", "a", "c"])
        #expect(KubernetesColumn.lastRun.sorted(rows, ascending: false).map(\.name) == ["a", "b", "c"])
    }

    @Test func deploymentDetailsExposeRolloutProgressAndObservedGeneration() throws {
        let data = Data("""
        {"items":[{"metadata":{"name":"web","generation":8},
          "spec":{"replicas":3,"strategy":{"type":"RollingUpdate"}},
          "status":{"observedGeneration":7,"replicas":4,"updatedReplicas":2,"availableReplicas":3,
                    "conditions":[{"type":"Progressing","status":"False","reason":"ProgressDeadlineExceeded"},
                                  {"type":"Available","status":"True"}]}}]}
        """.utf8)
        let deployment = try #require(KubernetesResource.parseList(data, kind: .deployments).first)
        let rows = deployment.details
        #expect(rows.first { $0.label == "Generation" }?.value == "8")
        #expect(rows.first { $0.label == "Observed generation" }?.value == "7")
        #expect(rows.first { $0.label == "Total replicas" }?.value == "4")
        #expect(rows.first { $0.label == "Updated" }?.value == "2")
        #expect(rows.filter { $0.label == "Condition" }.map(\.value) == [
            "Progressing · False · ProgressDeadlineExceeded", "Available · True"
        ])
    }

    private func deploymentData(paused: Bool = false, annotated: Bool = false, status: String = "{}") -> Data {
        let metadata = annotated ? #"{"annotations":{"keep":"original"}}"# : "{}"
        return Data("""
        {"apiVersion":"apps/v1","kind":"Deployment",
         "metadata":{"name":"api","namespace":"tools","uid":"d1","resourceVersion":"42","generation":8},
         "spec":{"replicas":2,"paused":\(paused),"template":{"metadata":\(metadata)}},"status":\(status)}
        """.utf8)
    }

    private func deployment(_ data: Data) throws -> KubernetesResource {
        let list = Data(#"{"items":["#.utf8) + data + Data("]}".utf8)
        return try #require(KubernetesResource.parseList(list, kind: .deployments).first)
    }

    @Test func deploymentPatchesCheckIdentityAndVersionAndPreserveAnnotations() throws {
        func operations(_ resource: KubernetesResource, replicas: Int?) throws -> [[String: Any]] {
            let patch = try resource.workloadPatch(replicas.map(WorkloadAction.scale) ?? .restart)
            #expect(!patch.contains("\\/"))
            return try #require(JSONSerialization.jsonObject(with: Data(patch.utf8)) as? [[String: Any]])
        }
        let resource = try deployment(deploymentData(annotated: true))
        let scale = try operations(resource, replicas: 0)
        #expect(scale.compactMap { $0["op"] as? String } == ["test", "test", "add"])
        #expect(scale.compactMap { $0["path"] as? String } == [
            "/metadata/uid", "/metadata/resourceVersion", "/spec/replicas"
        ])
        #expect(scale.first?["value"] as? String == "d1")
        #expect(scale.dropFirst().first?["value"] as? String == "42")
        #expect(scale.last?["value"] as? Int == 0)
        #expect(throws: KubernetesError.invalidTarget) { try resource.workloadPatch(.scale(-1)) }
        #expect(throws: KubernetesError.invalidTarget) { try resource.workloadPatch(.scale(Int.max)) }
        let restart = try operations(resource, replicas: nil)
        let timestamp = try #require(restart.last?["value"] as? String)
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        #expect((try? Date(timestamp, strategy: format)) != nil)
        #expect(restart.compactMap { $0["path"] as? String } == [
            "/metadata/uid", "/metadata/resourceVersion", "/spec/template/metadata/annotations/kubectl.kubernetes.io~1restartedAt"
        ])
        let unannotated = try deployment(deploymentData())
        let create = try operations(unannotated, replicas: nil)
        #expect(create.dropLast().last?["path"] as? String == "/spec/template/metadata/annotations")
        let paused = try deployment(deploymentData(paused: true))
        #expect(paused.paused && paused.rolloutFinished)
        #expect(throws: KubernetesError.pausedDeployment) { try paused.workloadPatch(.restart) }
        #expect(try operations(paused, replicas: 3).last?["value"] as? Int == 3)
    }

    @Test func rolloutWaitsForCurrentGenerationAndAllRevisionsToConverge() throws {
        let resource = try deployment(deploymentData())
        let complete = #"{"observedGeneration":8,"updatedReplicas":2,"readyReplicas":2,"availableReplicas":2,"replicas":2}"#
        let old = complete.replacingOccurrences(of: "8", with: "7")
        let surge = complete.replacingOccurrences(of: #""replicas":2"#, with: #""replicas":3"#)
        for state in [old, surge] {
            let pending = try resource.workloadResponse(deploymentData(status: state))
            #expect(!pending.rolloutFinished)
        }
        let done = try resource.workloadResponse(deploymentData(status: complete))
        #expect(done.rolloutFinished)
        #expect(done.desiredReplicas == 2)
        #expect(done.rollout == "Complete · 2/2 updated · 2/2 ready")
        let failure = #"{"observedGeneration":8,"conditions":[{"type":"Progressing","status":"False","reason":"ProgressDeadlineExceeded"}]}"#
        let failed = try resource.workloadResponse(deploymentData(status: failure))
        #expect(failed.rolloutFinished && failed.rollout.hasPrefix("Failed"))
        let input = String(decoding: deploymentData(), as: UTF8.self)
        let replaced = Data(input.replacingOccurrences(of: "d1", with: "d2").utf8)
        #expect(throws: KubernetesError.replacedResource) { try resource.workloadResponse(replaced) }
        let unrelated = Data(input.replacingOccurrences(of: "tools", with: "other").utf8)
        #expect(throws: KubernetesError.invalidResponse) { try resource.workloadResponse(unrelated) }
        let stale = KubernetesError.requestError("Error from server (Conflict): private data")
        #expect(stale == .updateRejected)
        #expect(!stale.localizedDescription.contains("private data"))
    }

    private func workload(_ kind: KubernetesKind, spec: String = "{}", state: String = "{}", owner: String = "[]")
        throws -> (KubernetesResource, Data) {
        let version = kind == .jobs || kind == .cronJobs ? "batch/v1" : "apps/v1"
        let item = Data("""
        {"apiVersion":"\(version)","kind":"\(kind.singularTitle)",
         "metadata":{"name":"task","namespace":"tools","uid":"original","generation":2,"resourceVersion":"42",
                     "ownerReferences":\(owner)},"spec":\(spec),"status":\(state)}
        """.utf8)
        let list = Data(#"{"items":["#.utf8) + item + Data("]}".utf8)
        return (try #require(KubernetesResource.parseList(list, kind: kind).first), item)
    }

    @Test func workloadChangesRespectControllerOwnershipAndSuspension() throws {
        func changes(_ resource: KubernetesResource, _ action: WorkloadAction) throws -> [[String: Any]] {
            let patch = try resource.workloadPatch(action)
            let ops = try #require(JSONSerialization.jsonObject(with: Data(patch.utf8)) as? [[String: Any]])
            #expect(ops.prefix(2).compactMap { $0["value"] as? String } == ["original", "42"])
            return ops
        }
        let (standalone, _) = try workload(.replicaSets)
        #expect(try changes(standalone, .scale(0)).last?["value"] as? Int == 0)
        let owner = #"[{"kind":"OtherOperator","name":"app","uid":"external","controller":true}]"#
        let (managed, _) = try workload(.replicaSets, owner: owner)
        #expect(managed.workloadActions.isEmpty)
        #expect(throws: KubernetesError.invalidTarget) { try managed.workloadPatch(.scale(2)) }
        for kind in [KubernetesKind.deployments, .jobs, .cronJobs] {
            let field = kind == .deployments ? "paused" : "suspend"
            let (active, _) = try workload(kind)
            let ops = try changes(active, .pause)
            #expect(ops.last?["path"] as? String == "/spec/\(field)")
            #expect(ops.last?["value"] as? Bool == true)
            #expect(throws: KubernetesError.invalidTarget) { try active.workloadPatch(.resume) }
            let (paused, _) = try workload(kind, spec: "{\"\(field)\":true}")
            #expect(paused.paused && paused.rolloutFinished)
            #expect(try changes(paused, .resume).last?["value"] as? Bool == false)
        }
    }

    @Test func rolloutTracksPartitionsManualReplacementAndScheduledNodes() throws {
        let spec = #"{"replicas":3,"template":{"spec":{}},"updateStrategy":{"rollingUpdate":{"partition":1}}}"#
        let state = """
        {"observedGeneration":2,"replicas":3,"readyReplicas":3,"updatedReplicas":2,
         "currentRevision":"a","updateRevision":"b"}
        """
        let (partitioned, _) = try workload(.statefulSets, spec: spec, state: state)
        #expect(partitioned.rolloutFinished && partitioned.rollout.contains("Partition 1"))
        #expect(try partitioned.workloadPatch(.scale(4)).contains("/spec/replicas"))
        let unpartitioned = spec.replacingOccurrences(of: "partition\":1", with: "partition\":0")
        let (waiting, _) = try workload(.statefulSets, spec: unpartitioned, state: state)
        #expect(!waiting.rolloutFinished)
        let manualSpec = #"{"replicas":3,"template":{"spec":{}},"updateStrategy":{"type":"OnDelete"}}"#
        let (manual, _) = try workload(.statefulSets, spec: manualSpec, state: state)
        #expect(manual.rolloutFinished && manual.rollout.contains("OnDelete"))
        let daemon = """
        {"observedGeneration":2,"desiredNumberScheduled":3,"currentNumberScheduled":3,"numberAvailable":3,
         "numberReady":3,"updatedNumberScheduled":3}
        """
        let (agent, _) = try workload(.daemonSets, spec: manualSpec, state: daemon)
        #expect(agent.rolloutFinished && agent.rollout.hasPrefix("Complete"))
        #expect(try agent.workloadPatch(.restart).contains("kubectl.kubernetes.io~1restartedAt"))
        #expect(throws: KubernetesError.invalidTarget) { try agent.workloadPatch(.scale(2)) }
        let stale = daemon.replacingOccurrences(of: "Generation\":2", with: "Generation\":1")
        #expect(try !workload(.daemonSets, spec: manualSpec, state: stale).0.rolloutFinished)
    }

    @Test func newJobsUseFreshIdentityAndOnlyTheConfirmedSourceRevision() throws {
        typealias Object = [String: Any]
        let spec = """
        {"manualSelector":true,"selector":{"matchLabels":{"job-name":"old"}},"suspend":true,
         "template":{"metadata":{"labels":{"batch.kubernetes.io/controller-uid":"old","job-name":"old","app":"task"}},
                     "spec":{"containers":[{"name":"worker","image":"example.invalid/worker"}],"restartPolicy":"Never"}}}
        """
        let failure = #"{"conditions":[{"type":"Failed","status":"True"}]}"#
        let (failed, source) = try workload(.jobs, spec: spec, state: failure)
        #expect(failed.workloadActions == [.retry])
        let retry = try failed.jobRequest(.retry, source: source)
        let job = try #require(JSONSerialization.jsonObject(with: retry.data) as? Object)
        let metadata = try #require(job["metadata"] as? Object)
        #expect(metadata["uid"] == nil && metadata["ownerReferences"] == nil && job["status"] == nil)
        #expect(metadata["name"] as? String == retry.name)
        #expect(retry.name.hasPrefix("task-retry-") && retry.name.count <= 63)
        let copy = try #require(job["spec"] as? Object)
        #expect(copy["selector"] == nil && copy["manualSelector"] == nil)
        #expect(copy["suspend"] as? Bool == false)
        let template = try #require(copy["template"] as? Object)
        let labels = (template["metadata"] as? Object)?["labels"] as? [String: String]
        #expect(labels == ["app": "task"])
        let changed = String(decoding: source, as: UTF8.self).replacingOccurrences(of: "42", with: "43")
        #expect(throws: KubernetesError.updateRejected) { try failed.jobRequest(.retry, source: Data(changed.utf8)) }
        let replaced = String(decoding: source, as: UTF8.self).replacingOccurrences(of: "original", with: "replacement")
        #expect(throws: KubernetesError.replacedResource) { try failed.jobRequest(.retry, source: Data(replaced.utf8)) }
        let cronSpec = "{\"jobTemplate\":{\"spec\":\(spec)}}"
        let (cron, cronData) = try workload(.cronJobs, spec: cronSpec)
        let run = try cron.jobRequest(.run, source: cronData)
        var response = try #require(JSONSerialization.jsonObject(with: run.data) as? Object)
        var identity = try #require(response["metadata"] as? Object)
        identity["uid"] = "created"
        response["metadata"] = identity
        let data = try JSONSerialization.data(withJSONObject: response)
        let created = try cron.createdJob(data, expectedName: run.name)
        #expect(created.kind == .jobs && created.owner?.uid == cron.id)
        #expect(created.rolloutFinished && created.containers == ["worker"])
        #expect(throws: KubernetesError.invalidResponse) { try cron.createdJob(data, expectedName: retry.name) }
        #expect(throws: KubernetesError.invalidTarget) { try created.jobRequest(.retry, source: data) }
        #expect(KubernetesError.requestError("Error from server (AlreadyExists): private") == .updateRejected)
        #expect(KubernetesError.requestError("Error from server (NotFound): private") == .notFound)
    }

    @Test func nodeUsageAndControllerProperties() throws {
        let nodes = Data("""
        {"items":[{"metadata":{"name":"a","labels":{"node-role.kubernetes.io/worker":""}},
                   "spec":{"taints":[{"key":"dedicated","effect":"NoSchedule"}]},
                   "status":{"allocatable":{"cpu":"4","memory":"8Gi"},"conditions":[{"type":"Ready","status":"True"}]}}]}
        """.utf8)
        let metrics = Data(#"{"items":[{"metadata":{"name":"a"},"usage":{"cpu":"500m","memory":"2Gi"}}]}"#.utf8)
        let node = try #require(KubernetesResource.parseList(nodes, kind: .nodes, metrics: metrics).first)
        #expect(node.nodeUsage[.cpu] == 0.125)
        #expect(node.nodeUsage[.memory] == 0.25)
        #expect(node.nodeUsage[.disk] == nil)
        #expect(node.roles == ["worker"])
        #expect(node.taints.count == 1)
        let sets = Data("""
        {"items":[{"metadata":{"name":"web","annotations":{"deployment.kubernetes.io/revision":"3"}},
                   "spec":{"selector":{"matchLabels":{"app":"web"}},"template":{"spec":{
                   "containers":[{"image":"web:3"}],"initContainers":[{"image":"init:1"}],
                   "tolerations":[{"key":"dedicated"}]}}}}]}
        """.utf8)
        let set = try #require(KubernetesResource.parseList(sets, kind: .replicaSets).first)
        #expect(set.revision == 3)
        #expect(set.details.contains(.init(label: "Selector", value: "app=web")))
        #expect(set.details.contains(.init(label: "Images", value: "web:3\ninit:1")))
        #expect(set.schedulingRules["Tolerations"] == ["key=dedicated"])
    }

    @Test func nodePropertiesKeepCapacityAndAllocatableSeparate() throws {
        let data = Data("""
        {"items":[{"metadata":{"name":"node-a","annotations":{"note":"private"}},
          "status":{"nodeInfo":{"kernelVersion":"6.8","kubeletVersion":"v1.34"},
                    "capacity":{"cpu":"4","pods":"110","vendor.io/gpu":"1"},
                    "allocatable":{"cpu":"3500m","memory":"8Gi","pods":"100"},
                    "conditions":[{"type":"Ready","status":"True"}]}}]}
        """.utf8)
        let resource = try #require(KubernetesResource.parseList(data, kind: .nodes).first)
        let node = try #require(resource.nodeDetails)
        #expect(node.annotations == ["note"])
        #expect(node.conditions == [.init(label: "Ready", value: "True")])
        #expect(node.capacity.map(\.resource) == ["cpu", "memory", "pods", "vendor.io/gpu"])
        #expect(node.capacity.first?.allocatable == "3500m")
        #expect(node.capacity.last?.allocatable == "—")
        #expect(resource.details.contains(.init(label: "Kernel version", value: "6.8")))
    }

    @Test func dashboardAggregatesClusterHealthAndOrdersWarningsByLatestOccurrence() {
        let nodes = Data("""
        {"items":[
          {"metadata":{"name":"a"},"status":{"allocatable":{"cpu":"1500m","memory":"1Gi"},
            "conditions":[{"type":"Ready","status":"True"}]}},
          {"metadata":{"name":"b"},"status":{"allocatable":{"cpu":"2500m","memory":"3072Mi"},
            "conditions":[{"type":"Ready","status":"Unknown"}]}}
        ]}
        """.utf8)
        let metrics = Data("""
        {"items":[
          {"metadata":{"name":"b"},"usage":{"cpu":"500000000n","memory":"524288Ki"}},
          {"metadata":{"name":"a"},"usage":{"cpu":"500m","memory":"512Mi"}}
        ]}
        """.utf8)
        let pods = Data("""
        {"items":[
          {"status":{"phase":"Running","conditions":[{"type":"Ready","status":"True"}]}},
          {"status":{"phase":"Running","conditions":[{"type":"Ready","status":"False"}]}},
          {"status":{"phase":"Succeeded"}}
        ]}
        """.utf8)
        let events = Data("""
        {"items":[
          {"type":"Warning","metadata":{"name":"a"},"lastTimestamp":"2026-12-01T10:00:00Z"},
          {"type":"Normal","metadata":{"name":"b"}},
          {"type":"Warning","metadata":{"name":"c"},"series":{"lastObservedTime":"2026-12-01T11:00:00Z"}}
        ]}
        """.utf8)
        let dashboard = KubernetesDashboard(nodes: nodes, metrics: metrics, pods: pods, events: events,
                                            workloads: [.deployments: 2])
        #expect(dashboard.nodes?.total == 2)
        #expect(dashboard.nodes?.ready == 1)
        #expect(dashboard.cpu.used == 1)
        #expect(dashboard.cpu.allocatable == 4)
        #expect(dashboard.cpu.percent == 25)
        #expect(dashboard.memory.used == 1_073_741_824)
        #expect(dashboard.memory.percent == 25)
        #expect(dashboard.pods?.ready == 1)
        #expect(dashboard.pods?.succeeded == 1)
        #expect(dashboard.pods?.unhealthy == 1)
        #expect(dashboard.warnings?.map(\.name) == ["c", "a"])
    }

    @Test func dashboardExplainsUnavailableMetricsWithoutTreatingZeroAsMissing() {
        let nodes = Data(#"{"items":[{"metadata":{"name":"a"},"status":{"allocatable":{"cpu":"2","memory":"1Gi"}}}]}"#.utf8)
        let missing = KubernetesDashboard(nodes: nodes, metrics: nil, pods: nil, events: nil,
                                          workloads: [:], metricsError: .notFound)
        #expect(missing.metricsNote?.contains("Metrics Server") == true)
        #expect(missing.cpu.used == nil)
        let zero = Data(#"{"items":[{"metadata":{"name":"a"},"usage":{"cpu":"0","memory":"0"}}]}"#.utf8)
        let idle = KubernetesDashboard(nodes: nodes, metrics: zero, pods: nil, events: nil, workloads: [:])
        #expect(idle.metricsNote == nil)
        #expect(idle.cpu.percent == 0)
        #expect(idle.memory.percent == 0)
    }

    @Test func initialConnectionRetriesTransientFailuresOnly() {
        for error in [KubernetesError.networkUnavailable, .connectionTimeout, .connectionRefused,
                      .dnsError, .serverUnavailable] {
            #expect(error.isTransientConnectionError)
        }
        for error in [KubernetesError.unauthorized, .forbidden, .certificateError, .invalidConfig] {
            #expect(!error.isTransientConnectionError)
        }
    }

    @Test func dashboardDistinguishesMissingAccessAndIncompleteSamplesFromZero() {
        let nodes = Data("""
        {"items":[{"metadata":{"name":"a"},"status":{"allocatable":{"cpu":"2"}}},
                  {"metadata":{"name":"b"},"status":{"allocatable":{"cpu":"2"}}}]}
        """.utf8)
        let metrics = Data(#"{"items":[{"metadata":{"name":"a"},"usage":{"cpu":"0"}}]}"#.utf8)
        let empty = Data(#"{"items":[]}"#.utf8)
        let partial = KubernetesDashboard(nodes: nodes, metrics: metrics, pods: nil, events: empty,
                                          workloads: [.jobs: 0])
        #expect(partial.cpu.allocatable == 4)
        #expect(partial.cpu.used == nil)
        #expect(partial.cpu.percent == nil)
        #expect(partial.pods == nil)
        #expect(partial.workloads[.jobs] == 0)
        #expect(partial.workloads[.deployments] == nil)
        #expect(partial.warnings?.isEmpty == true)

        let restricted = KubernetesDashboard(nodes: nil, metrics: metrics, pods: empty, events: nil, workloads: [:])
        #expect(restricted.nodes == nil)
        #expect(restricted.cpu.used == 0)
        #expect(restricted.cpu.percent == nil)
        #expect(restricted.memory.used == nil)
        #expect(restricted.pods?.total == 0)
        #expect(restricted.warnings == nil)
    }

    @Test func servicePortsAreTheTcpServicePorts() throws {
        let data = Data("""
        {"items":[{"metadata":{"name":"web","namespace":"tools"},
        "spec":{"ports":[{"port":80,"targetPort":8080},{"port":53,"protocol":"UDP"}]}}]}
        """.utf8)
        let service = try #require(KubernetesResource.parseList(data, kind: .services).first)
        #expect(service.ports == [80])
        #expect(service.detail == "80/TCP · 53/UDP")
    }

    @Test func ingressLinksDefaultAndHTTPServiceBackendsOnly() throws {
        let data = Data("""
        {"items":[{"metadata":{"name":"public","namespace":"tools"},"spec":{
          "defaultBackend":{"service":{"name":"fallback","port":{"number":80}}},
          "rules":[{"host":"app.example.invalid","http":{"paths":[
            {"path":"/api","backend":{"service":{"name":"api","port":{"name":"https"}}}},
            {"path":"/assets","backend":{"resource":{"kind":"Bucket","name":"files"}}}
          ]}},{"http":{"paths":[{"backend":{"service":{"name":"web","port":{"number":8080}}}}]}}]
        }}]}
        """.utf8)
        let ingress = try #require(KubernetesResource.parseList(data, kind: .ingresses).first)
        #expect(ingress.backends.map(\.name) == ["fallback", "api", "web"])
        #expect(ingress.backends.map(\.port) == ["80", "https", "8080"])
        #expect(ingress.backends.map(\.path) == ["Default", "app.example.invalid/api", "/"])
        #expect(ingress.details.map(\.value) == ["Bucket/files"])
    }

    @Test func serviceEndpointsMergeSlicesAndOnlyLinkIdentifiedPodsInTheSameNamespace() throws {
        let data = Data(#"{"items":[{"metadata":{"name":"api","namespace":"tools","uid":"s1"}}]}"#.utf8)
        let service = try #require(KubernetesResource.parseList(data, kind: .services).first)
        let slices = Data("""
        {"items":[
          {"metadata":{"namespace":"tools","labels":{"kubernetes.io/service-name":"api"},
                       "ownerReferences":[{"kind":"Service","name":"api","uid":"s1"}]},
           "ports":[{"name":"http","port":8080},{"port":53,"protocol":"UDP"}],
           "endpoints":[
             {"addresses":["10.0.0.1"],"conditions":{"ready":true},
              "targetRef":{"kind":"Pod","namespace":"tools","name":"api","uid":"p1"}},
             {"addresses":["10.0.0.2"],"conditions":{"ready":false},
              "targetRef":{"kind":"Pod","name":"api","uid":"old"}}]},
          {"metadata":{"namespace":"tools","labels":{"kubernetes.io/service-name":"api"}},
           "endpoints":[
             {"addresses":["fd00::1"],"targetRef":{"kind":"Pod","namespace":"default","name":"api","uid":"p2"}},
             {"addresses":["fd00::2"],"targetRef":{"kind":"Pod","name":"api"}},
             {"addresses":["fd00::3"],"targetRef":{"kind":"Node","name":"api","uid":"p1"}},
             {"addresses":["fd00::4"]}]},
          {"metadata":{"namespace":"default","labels":{"kubernetes.io/service-name":"api"}},
           "endpoints":[{"addresses":["other-namespace"]}]},
          {"metadata":{"namespace":"tools","labels":{"kubernetes.io/service-name":"web"}},
           "endpoints":[{"addresses":["other-service"]}]},
          {"metadata":{"namespace":"tools","labels":{"kubernetes.io/service-name":"api"},
                       "ownerReferences":[{"kind":"Service","name":"api","uid":"replaced"}]},
           "endpoints":[{"addresses":["old-service"]}]}
        ]}
        """.utf8)
        let endpoints = try service.endpoints(from: slices)
        #expect(endpoints.map(\.address) == ["10.0.0.1", "10.0.0.2", "fd00::1", "fd00::2", "fd00::3", "fd00::4"])
        #expect(endpoints.first?.port == "http 8080/TCP, 53/UDP")
        #expect(endpoints.map(\.ready) == [true, false, nil, nil, nil, nil])
        let targets = endpoints.compactMap(\.podTarget)
        #expect(targets.map(\.uid) == ["p1", "old"])
        let list = try KubernetesResource.parseList(pods, kind: .pods)
        #expect(targets.flatMap { list.filter($0.matches) }.map(\.id) == ["p1"])
        #expect(try service.endpoints(from: Data(#"{"items":[]}"#.utf8)).isEmpty)
    }

    @Test func listsFollowOpaqueTokensAcrossEmptyPagesAndKeepSelectors() async throws {
        let path = "/api/v1/pods?fieldSelector=spec.nodeName%3Dnode-a"
        let base = path + "&limit=250"
        var requests: [String] = []
        let data = try await KubernetesClient.listData(path) { request in
            requests.append(request)
            switch requests.count {
            case 1:
                return Data(#"{"metadata":{"continue":"a+/=&%#?"},"items":[{"metadata":{"name":"first"}}]}"#.utf8)
            case 2:
                return Data(#"{"metadata":{"continue":"last"},"items":[]}"#.utf8)
            default:
                return Data(#"{"metadata":{"continue":""},"items":[{"metadata":{"name":"second"}}]}"#.utf8)
            }
        }
        #expect(requests == [base, base + "&continue=a%2B%2F%3D%26%25%23%3F", base + "&continue=last"])
        #expect(try KubernetesResource.parseList(data, kind: .pods).map(\.name) == ["first", "second"])
        let dashboard = KubernetesDashboard(nodes: nil, metrics: nil, pods: data, events: nil, workloads: [:])
        #expect(dashboard.pods?.total == 2)
    }

    @Test func metricsDoNotRequireLimitSupport() async throws {
        let path = "/apis/metrics.k8s.io/v1beta1/nodes"
        let sample = Data(#"{"items":[{"metadata":{"name":"node-a"},"usage":{"cpu":"1"}}]}"#.utf8)
        let data = try await KubernetesClient.listData(path) { request in
            #expect(request == path)
            return sample
        }
        #expect(data == sample)
    }

    @Test func listsRejectMalformedOrEndlessPaginationAndDoNotReturnPartialData() async {
        let path = "/api/v1/pods"
        let first = Data(#"{"metadata":{"continue":"next"},"items":[{"metadata":{"name":"first"}}]}"#.utf8)
        await #expect(throws: KubernetesError.invalidResponse) {
            try await KubernetesClient.listData(path) { _ in first }
        }
        await #expect(throws: KubernetesError.invalidResponse) {
            try await KubernetesClient.listData(path) { _ in
                Data(#"{"metadata":{"continue":42},"items":[]}"#.utf8)
            }
        }
        await #expect(throws: KubernetesError.tooLarge) {
            try await KubernetesClient.listData(path, byteLimit: first.count) { _ in first }
        }
        await #expect(throws: KubernetesError.tooLarge) {
            var count = 0
            return try await KubernetesClient.listData(path) { _ in
                count += 1
                guard count <= 256 else { throw KubernetesError.invalidResponse }
                return Data(#"{"metadata":{"continue":"\#(count)"},"items":[]}"#.utf8)
            }
        }
        await #expect(throws: KubernetesError.forbidden) {
            try await KubernetesClient.listData(path) { request in
                guard request == path + "?limit=250" else { throw KubernetesError.forbidden }
                return first
            }
        }
    }

    @Test func networkFailuresReportSpecificCausesWithoutExposingServerDetails() {
        let cases: [(String, KubernetesError)] = [
            ("dial tcp: connect: no route to host", .networkUnavailable),
            ("dial tcp: connect: operation not permitted", .networkUnavailable),
            ("dial tcp: connect: connection refused", .connectionRefused),
            ("context deadline exceeded", .connectionTimeout),
            ("lookup host: no such host", .dnsError),
            ("tls: failed to verify certificate: x509: unknown authority", .certificateError)
        ]
        for (detail, expected) in cases {
            let error = KubernetesError.requestError("private-server: " + detail)
            #expect(error == expected)
            #expect(!error.localizedDescription.contains("private-server"))
        }
    }

    @Test func waitingContainersAndMissingPreviousLogsHaveSpecificErrors() {
        let waiting = "Error from server (BadRequest): container is waiting to start: image pull failed"
        #expect(KubernetesError.requestError(waiting) == .containerWaiting)
        #expect(KubernetesError.requestError("Error from server (BadRequest): previous terminated container not found") == .noPreviousLogs)
        #expect(KubernetesError.requestError("Error from server (BadRequest): invalid patch") == .updateRejected)
    }

    @Test func emptyDashboardDiffersFromAnEmptyCluster() {
        let unavailable = KubernetesDashboard(nodes: nil, metrics: nil, pods: nil, events: nil, workloads: [:])
        #expect(!unavailable.hasData)
        let empty = KubernetesDashboard(nodes: nil, metrics: nil, pods: Data(#"{"items":[]}"#.utf8), events: nil, workloads: [:])
        #expect(empty.hasData)
    }

    @Test func failuresNeverExposeServerText() {
        let error = KubernetesError.requestError("Error from server (Forbidden): sensitive text")
        #expect(error == .forbidden)
        #expect(!error.localizedDescription.contains("sensitive text"))
        #expect(KubernetesError.requestError("You must be logged in to the server") == .unauthorized)
        #expect(throws: KubernetesError.invalidResponse) {
            try KubernetesResource.parseList(Data("{}".utf8), kind: .nodes)
        }
    }
}
