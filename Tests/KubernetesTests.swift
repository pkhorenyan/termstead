import Foundation
import Testing
@testable import Termstead

struct KubernetesTests {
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

    @Test func localValidationPreservesContextSelectionAndProtectsCredentials() async throws {
        let client = try await KubernetesClient.open(config: config)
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
            await #expect(throws: KubernetesError.externalFiles) { try await KubernetesClient.open(config: unsafe) }
        }
        let exec = "exec: {apiVersion: client.authentication.k8s.io/v1beta1, command: /usr/bin/false}"
        for field in [exec, "auth-provider: {name: oidc}"] {
            let unsafe = config.replacingOccurrences(of: "token: disposable-test-token", with: field)
            await #expect(throws: KubernetesError.plugins) { try await KubernetesClient.open(config: unsafe) }
        }
        let ca = config.replacingOccurrences(of: "https://north.invalid", with: "https://north.invalid, certificate-authority: ca.crt")
        await #expect(throws: KubernetesError.externalFiles) { try await KubernetesClient.open(config: ca) }
        let insecure = config.replacingOccurrences(of: "https://north.invalid", with: "http://north.invalid")
        await #expect(throws: KubernetesError.insecureServer) { try await KubernetesClient.open(config: insecure) }
    }

    @Test func podIdentityAndDetailsAreNamespaceAware() throws {
        let list = try KubernetesResource.parseList(pods, kind: .pods)
        #expect(list.map(\.id) == ["p2", "p1"])
        let pod = try #require(list.last)
        #expect(pod.status == "CrashLoopBackOff")
        #expect(pod.containers == ["web", "metrics"])
        #expect(pod.ports == [8080, 9090])
        #expect(pod.detail == "1/2 ready · 3 restarts")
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
