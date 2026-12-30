import SwiftUI
import UniformTypeIdentifiers

enum StaffPassword {
    static func generate() -> String {
        let groups = [Array("ABCDEFGHJKLMNPQRSTUVWXYZ"), Array("abcdefghijkmnopqrstuvwxyz"),
                      Array("23456789"), Array("!@#$%+-_")]
        let characters = groups.flatMap { $0 }
        var generator = SystemRandomNumberGenerator()
        var result = groups.compactMap { $0.randomElement(using: &generator) }
        while result.count < 18 {
            if let next = characters.randomElement(using: &generator) { result.append(next) }
        }
        return String(result.shuffled(using: &generator))
    }
}

/// Keep one-time values on this device and expire them automatically.
struct CopyPrivateValue: View {
    @EnvironmentObject private var i18n: I18nStore
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [
                .localOnly: true, .expirationDate: Date().addingTimeInterval(120)
            ])
            copied = true
        } label: {
            Label(copied ? i18n.shop("Copied for 2 minutes", "已复制，有效期 2 分钟") : i18n.shop("Copy", "复制"),
                  systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .onChange(of: text) { copied = false }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(4)); copied = false } catch {}
        }
    }
}

struct StaffPasswordActions: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.scenePhase) private var phase
    @Binding var password: String
    var confirm: Binding<String>?
    @State private var generated = false
    @State private var revealed = false

    var body: some View {
        Button {
            let value = StaffPassword.generate()
            password = value
            confirm?.wrappedValue = value
            generated = true
            revealed = false
        } label: {
            Label(i18n.shop("Generate password", "生成密码"), systemImage: "key")
        }
        if generated && !password.isEmpty {
            if revealed && phase == .active {
                Text(password).font(.body.monospaced()).privacySensitive()
            }
            Button(revealed ? i18n.shop("Hide password", "隐藏密码") : i18n.shop("Show password", "显示密码")) {
                revealed.toggle()
            }
            CopyPrivateValue(text: password)
        }
    }
}

struct RecoveryCodePrintButton: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var presentation: ScenePresentationContext
    let codes: [String]

    var body: some View {
        Button {
            guard !codes.isEmpty, let view = presentation.topViewController?.view else { return }
            let title = i18n.t("profile.mfaBackupTitle")
            let format = UISimpleTextPrintFormatter(text: ([title, ""] + codes).joined(separator: "\n"))
            format.font = .monospacedSystemFont(ofSize: 16, weight: .regular)
            format.perPageContentInsets = UIEdgeInsets(top: 48, left: 48, bottom: 48, right: 48)
            let info = UIPrintInfo(dictionary: nil)
            info.outputType = .grayscale
            info.jobName = title
            let controller = UIPrintInteractionController.shared
            controller.printInfo = info
            controller.printFormatter = format
            let anchor = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            let presented = controller.present(from: anchor, in: view, animated: true) { controller, _, _ in
                controller.printFormatter = nil
            }
            if !presented { controller.printFormatter = nil }
        } label: {
            Label(i18n.shop("Print recovery codes", "打印恢复码"), systemImage: "printer")
        }
        .disabled(!UIPrintInteractionController.isPrintingAvailable)
    }
}
