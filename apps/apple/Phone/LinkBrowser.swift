import DwpFeed
import SwiftUI

// Linking a browser or a command line client to this phone's rider (dwp
// #97). The rider's site (or dwp-api-call) shows a code, the first eight hex
// digits of its device id; this phone sends it, and dwp-api links that
// device to the phone's rider, as the phone vouches for its watch. Only a
// browser or client asking right now to be this rider can be linked.

/// You → Link a browser.
struct LinkBrowserView: View {
    let rider: String
    @State private var code = ""
    @State private var sending = false
    @State private var result: (ok: Bool, text: String)?
    @FocusState private var focused: Bool

    var body: some View { screenBody.screenName("link-browser") }

    @ViewBuilder private var screenBody: some View {
        Form {
            Section {
                Text("On \(rider).downwind.pro, tap Sign in at the bottom of any page. Enter the code the page shows to let that browser change your runs.")
                    .font(.subheadline).foregroundStyle(.secondary)
                TextField("A3F9-12BC", text: $code)
                    .font(.title2.monospaced())
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit(send)
                Button(action: send) {
                    HStack {
                        Text("Link")
                        if sending { Spacer(); ProgressView() }
                    }
                }
                .disabled(sending || LinkBrowserAPI.clean(code) == nil)
            }
            if let result {
                Section {
                    Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .foregroundStyle(result.ok ? Color.green : Color.orange)
                }
            }
        }
        .navigationTitle("Link a browser")
        .onAppear { focused = true }
    }

    private func send() {
        guard let c = LinkBrowserAPI.clean(code), !sending else { return }
        sending = true
        result = nil
        Task {
            let r = await LinkBrowserAPI.link(code: c)
            sending = false
            switch r {
            case .linked:
                result = (true, "Linked. That browser is \(rider) now.")
                code = ""
            case .refused(let why):
                result = (false, why)
            case .unreachable:
                result = (false, "Couldn't reach downwind.pro. Try again in a bit.")
            }
        }
    }
}

/// POST /app/link {code}.
enum LinkBrowserAPI {
    enum Result: Equatable { case linked, refused(String), unreachable }

    private struct Body: Encodable {
        var key: String
        var code: String
    }

    private struct Refusal: Decodable {
        var error: String
    }

    /// The code as dwp-api takes it (8 hex digits), or nil when it can't be one.
    static func clean(_ typed: String) -> String? {
        let c = typed.lowercased().filter { $0 != " " && $0 != "-" }
        return c.count == 8 && c.allSatisfy(\.isHexDigit) ? c : nil
    }

    static func link(code: String) async -> Result {
        guard let id = Identity.load(),
              let body = try? JSONEncoder().encode(Body(key: id.publicKey, code: code)),
              let sig = try? id.key.signature(for: body) else { return .unreachable }
        var req = URLRequest(url: AppAPI.app("link"))
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = FeedClient.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Signature")
        req.setValue(DeviceAbout.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let status = (resp as? HTTPURLResponse)?.statusCode else { return .unreachable }
        if status == 200 { return .linked }
        if status == 400, let r = try? JSONDecoder().decode(Refusal.self, from: data) { return .refused(r.error) }
        return .unreachable
    }
}
