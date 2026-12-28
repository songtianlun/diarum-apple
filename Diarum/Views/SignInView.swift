import DiarumCore
import SwiftUI
import WebKit

struct SignInView: View {
    /// The session that ran out, when signing in again.
    var expired: Session?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lastServer") private var server = ""
    @State private var identity = ""
    @State private var password = ""
    @State private var provider: String?
    @State private var isBusy = false
    @State private var problem: LocalizedStringKey?
    @State private var singleSignOn: URL?
    @FocusState private var focus: Field?

    private enum Field { case server, identity, password }

    private var address: URL? { expired?.server ?? APIClient.serverURL(from: server) }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Image("Logo").resizable().scaledToFit().frame(width: 84, height: 84).clipShape(.rect(cornerRadius: 20))
                    Text("吾身").font(.system(size: 34, weight: .semibold, design: .serif)).foregroundStyle(.ink)
                    Text(expired == nil ? "一天一篇，打开即写，刚刚好。" : "登录已过期，请重新登录。本机的日记不受影响。")
                        .font(.subheadline).foregroundStyle(.faded).multilineTextAlignment(.center)
                }
                .padding(.top, 56)

                VStack(spacing: 0) {
                    if expired == nil {
                        field("server.rack", isLast: false) {
                            TextField("服务器地址，如 diary.example.com", text: $server)
                                .keyboardType(.URL).textContentType(.URL).focused($focus, equals: .server)
                                .accessibilityIdentifier("server")
                        }
                    }
                    field("person", isLast: false) {
                        TextField("用户名或邮箱", text: $identity)
                            .textContentType(.username).focused($focus, equals: .identity).accessibilityIdentifier("identity")
                    }
                    field("lock", isLast: true) {
                        SecureField("密码", text: $password)
                            .textContentType(.password).focused($focus, equals: .password).accessibilityIdentifier("password")
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(submit)
                .cardStyle()

                VStack(spacing: 14) {
                    if let problem { Text(problem).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
                    if address?.scheme == "http" {
                        Label("使用未加密的 HTTP 连接，请只在可信的网络中使用。", systemImage: "lock.open").font(.caption).foregroundStyle(.orange)
                    }
                    Button(action: submit) {
                        Group { if isBusy { ProgressView().tint(Color.paper) } else { Text("登录") } }
                            .font(.headline).foregroundStyle(Color.paper)
                            .frame(maxWidth: .infinity).frame(height: 52)
                            .background(canSubmit ? Color.accent : Color.accent.opacity(0.4), in: .rect(cornerRadius: 16))
                    }
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("sign-in")
                    if let provider {
                        Button { singleSignOn = address } label: {
                            Label("使用 \(provider) 登录", systemImage: "person.badge.key")
                                .font(.headline).frame(maxWidth: .infinity).frame(height: 52)
                                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accent.opacity(0.5)) }
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper.ignoresSafeArea())
        .task(id: address) {
            provider = nil
            guard let address else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let options = try? await APIClient(server: address).signInOptions(), !Task.isCancelled else { return }
            provider = options.oidc?.enabled == true ? options.oidc?.name ?? "SSO" : nil
        }
        .sheet(item: $singleSignOn) { server in
            SingleSignOnView(server: server) { result in
                singleSignOn = nil
                switch result {
                case .success(let session): finish(session)
                case .failure: problem = "单点登录没有完成，请重试"
                }
            }
        }
    }

    private var canSubmit: Bool { address != nil && !identity.isEmpty && !password.isEmpty && !isBusy }

    private func field(_ symbol: String, isLast: Bool, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.faded).frame(width: 22)
            content()
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
        .overlay(alignment: .bottom) { if !isLast { Divider().padding(.leading, 50) } }
    }

    private func submit() {
        guard canSubmit, let address else { return }
        focus = nil
        isBusy = true
        problem = nil
        Task {
            defer { isBusy = false }
            do {
                finish(try await APIClient(server: address).signIn(identity: identity.trimmingCharacters(in: .whitespaces), password: password))
            } catch APIError.unauthorized {
                problem = "用户名或密码不对"
            } catch APIError.offline {
                problem = "连不上服务器，请检查地址和网络"
            } catch {
                problem = "这个地址似乎不是 Diarum 服务器"
            }
        }
    }

    private func finish(_ session: Session) {
        model.signIn(session)
        dismiss()
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

/// Single sign-on happens on the identity provider's own web page; this is
/// the only web view in the app. Diarum sends the browser back to
/// "/login#oidc=…" with a one-time cookie, which is exchanged for a session.
private struct SingleSignOnView: View {
    let server: URL
    let onFinish: (Result<Session, Error>) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Page(server: server, onFinish: onFinish)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("登录")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private struct Page: UIViewRepresentable {
        let server: URL
        let onFinish: (Result<Session, Error>) -> Void

        @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
            let page: Page
            private var isDone = false
            init(_ page: Page) { self.page = page }

            func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
                guard let url = action.request.url, url.host == page.server.host, url.port == page.server.port, url.path == "/login" else {
                    return decisionHandler(.allow)
                }
                decisionHandler(.cancel)
                guard !isDone else { return }
                isDone = true
                Task {
                    do {
                        guard url.fragment == "oidc=ok" else { throw APIError.unauthorized }
                        let host = page.server.host ?? ""
                        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies().filter { $0.domain == host }
                        page.onFinish(.success(try await APIClient(server: page.server).exchangeSingleSignOn(cookies: cookies)))
                    } catch {
                        page.onFinish(.failure(error))
                    }
                }
            }
        }

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.navigationDelegate = context.coordinator
            view.load(URLRequest(url: server.appending(path: "api/v1/auth/oidc/login")))
            return view
        }

        func updateUIView(_ view: WKWebView, context: Context) {}
    }
}
