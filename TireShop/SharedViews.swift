import SwiftUI
import UIKit
import QuickLook
import UniformTypeIdentifiers

/// The UIKit presentation anchor for one SwiftUI scene. Keeping this scene
/// scoped prevents a second iPad window from receiving card, print, or system
/// education controllers launched from the first window.
@MainActor
final class ScenePresentationContext: ObservableObject {
    weak var window: UIWindow?

    var topViewController: UIViewController? {
        window?.rootViewController?.tireShopTopPresentedViewController
    }
}

struct SceneWindowReader: UIViewRepresentable {
    let context: ScenePresentationContext

    func makeUIView(context: Context) -> SceneWindowReaderView {
        let view = SceneWindowReaderView()
        view.onWindowChange = { [weak presentationContext = self.context] window in
            presentationContext?.window = window
        }
        return view
    }

    func updateUIView(_ uiView: SceneWindowReaderView, context: Context) {
        uiView.onWindowChange = { [weak presentationContext = self.context] window in
            presentationContext?.window = window
        }
        self.context.window = uiView.window
    }
}

final class SceneWindowReaderView: UIView {
    var onWindowChange: ((UIWindow?) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window)
    }
}

extension UIViewController {
    var tireShopTopPresentedViewController: UIViewController {
        if let presentedViewController {
            return presentedViewController.tireShopTopPresentedViewController
        }
        if let navigationController = self as? UINavigationController {
            return navigationController.visibleViewController?.tireShopTopPresentedViewController ?? navigationController
        }
        if let tabBarController = self as? UITabBarController {
            return tabBarController.selectedViewController?.tireShopTopPresentedViewController ?? tabBarController
        }
        return self
    }
}

enum AppVersion {
    private static let version = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleShortVersionString"
    ) as? String

    private static let build = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleVersion"
    ) as? String

    static var displayValue: String {
        switch (version?.nilIfBlank, build?.nilIfBlank) {
        case let (version?, build?): return "\(version) (\(build))"
        case let (version?, nil): return version
        case let (nil, build?): return build
        case (nil, nil): return "—"
        }
    }

    static var compactDisplayValue: String {
        guard displayValue != "—" else { return displayValue }
        return "v\(displayValue)"
    }
}

/// A file reference suitable for driving a `.sheet(item:)` QuickLook preview.
final class PreviewFile: Identifiable {
    let id = UUID()
    let url: URL

    init(url: URL) {
        self.url = url
    }

    deinit {
        TemporaryDownloadStore.remove(url)
    }
}

struct PreparedCameraUpload: Sendable {
    let url: URL
    let filename: String
    let mimeType: String
}

struct CameraUploadPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss

    let temporaryPrefix: String
    let fallbackFilenamePrefix: String
    let onPrepared: (Result<PreparedCameraUpload, Error>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.mediaTypes = [UTType.image.identifier]
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private struct SendableImage: @unchecked Sendable {
            let value: UIImage
        }

        private let parent: CameraUploadPicker

        init(parent: CameraUploadPicker) {
            self.parent = parent
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let sourceURL = info[.imageURL] as? URL {
                prepare(sourceURL)
                return
            }

            guard let image = info[.originalImage] as? UIImage else {
                finish(.failure(APIError(status: 0, message: "Could not read the captured photo.")))
                return
            }

            let sendableImage = SendableImage(value: image)
            let filename = "\(parent.fallbackFilenamePrefix) \(Int(Date().timeIntervalSince1970)).jpg"
            let temporaryPrefix = parent.temporaryPrefix

            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result: Result<PreparedCameraUpload, Error>
                do {
                    guard let data = sendableImage.value.jpegData(compressionQuality: 0.92) else {
                        throw APIError(status: 0, message: "Could not encode the captured photo.")
                    }
                    let url = try UploadFilePreparation.writeTemporaryDataSynchronously(
                        data,
                        filename: filename,
                        prefix: temporaryPrefix
                    )
                    result = .success(PreparedCameraUpload(
                        url: url,
                        filename: filename,
                        mimeType: "image/jpeg"
                    ))
                } catch {
                    result = .failure(error)
                }

                DispatchQueue.main.async {
                    self?.finish(result)
                }
            }
        }

        private func prepare(_ sourceURL: URL) {
            let temporaryPrefix = parent.temporaryPrefix
            Task { [weak self] in
                let result: Result<PreparedCameraUpload, Error>
                do {
                    let copied = try await UploadFilePreparation.copySecurityScopedFile(
                        sourceURL,
                        prefix: temporaryPrefix
                    )
                    let type = UTType(filenameExtension: sourceURL.pathExtension)
                    result = .success(PreparedCameraUpload(
                        url: copied,
                        filename: sourceURL.lastPathComponent,
                        mimeType: type?.preferredMIMEType ?? "application/octet-stream"
                    ))
                } catch {
                    result = .failure(error)
                }
                self?.finish(result)
            }
        }

        private func finish(_ result: Result<PreparedCameraUpload, Error>) {
            parent.onPrepared(result)
            parent.dismiss()
        }
    }
}

/// Presents the system AirPrint sheet for a printable file (e.g. a PDF at a local URL).
enum DocumentPrinter {
    static func print(url: URL, jobName: String, from presenter: UIViewController?) {
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = jobName
        controller.printInfo = info
        controller.printingItem = url
        let completion: UIPrintInteractionController.CompletionHandler = { _, _, _ in
            TemporaryDownloadStore.remove(url)
        }
        if let view = presenter?.view {
            let anchor = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            controller.present(from: anchor, in: view, animated: true, completionHandler: completion)
        } else {
            controller.present(animated: true, completionHandler: completion)
        }
    }
}

/// Shared QuickLook preview for local file URLs (PDFs, images, documents).
struct QuickLookSheet: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss

    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url) {
            dismiss()
        }
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let previewController = QLPreviewController()
        previewController.dataSource = context.coordinator
        previewController.navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: context.coordinator,
            action: #selector(Coordinator.dismissPreview)
        )
        return UINavigationController(rootViewController: previewController)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        private let onDismiss: () -> Void

        init(url: URL, onDismiss: @escaping () -> Void) {
            self.url = url
            self.onDismiss = onDismiss
        }

        @objc func dismissPreview() {
            onDismiss()
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

/// Keep the same controls (including field focus and edits) when text grows.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    private let alignment: VerticalAlignment
    private let spacing: CGFloat
    private let stacked: Bool?
    private let content: Content

    init(
        alignment: VerticalAlignment = .center,
        spacing: CGFloat = Theme.Space.sm,
        stacked: Bool? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.stacked = stacked
        self.content = content()
    }

    var body: some View {
        let layout = (stacked ?? textSize.isAccessibilitySize)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

/// Keep sibling destinations one tap away. Measure the actual localized
/// labels before deciding whether the row needs to scroll.
struct SectionTabs<Value: Hashable>: View {
    enum Style { case section, filter }

    @Binding private var selection: Value
    private let title: String
    private let options: [Value]
    private let style: Style
    private let label: (Value) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.locale) private var locale
    @State private var viewport: CGFloat?

    init(_ title: String, selection: Binding<Value>, options: [Value], style: Style = .section,
         label: @escaping (Value) -> String) {
        self.title = title
        self._selection = selection
        self.options = options
        self.style = style
        self.label = label
    }

    var body: some View {
        if style == .filter && textSize < .xLarge {
            Picker(LocalizedStringKey(title), selection: $selection) {
                ForEach(options, id: \.self) { value in Text(LocalizedStringKey(label(value))).tag(value) }
            }
            .pickerStyle(.segmented)
        } else {
            tabs
        }
    }

    private var tabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                row.frame(minWidth: viewport)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if width >= 44 { viewport = width }
            }
            .onChange(of: viewport) { previous, _ in
                // Leave the initial leading position alone while the navigation bar settles.
                if previous != nil || selection != options.first { proxy.scrollTo(selection, anchor: .center) }
            }
            .onChange(of: textSize) { _, _ in proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: locale) { _, _ in proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: options) { _, values in
                if values.contains(selection) { proxy.scrollTo(selection, anchor: .center) }
            }
            .onChange(of: selection) { _, value in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo(value, anchor: .center)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(alignment: .bottom) {
            if style == .section { Theme.border.frame(height: 1) }
            else { Capsule().fill(Color(uiColor: .tertiarySystemFill)) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LocalizedStringKey(title))
    }

    private var tabFont: Font {
        style == .section && !textSize.isAccessibilitySize ? .subheadline : .footnote
    }

    private var row: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { value in
                let active = value == selection
                Button {
                    if !active { selection = value }
                } label: {
                    Text(LocalizedStringKey(label(value)))
                        .font(tabFont.weight(.semibold))
                        .foregroundStyle(active ? (style == .section ? Theme.primary : Theme.text) : Theme.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, textSize.isAccessibilitySize ? Theme.Space.md : Theme.Space.sm)
                        .padding(.vertical, Theme.Space.sm)
                        // A long label can wrap inside one screen. Give shorter
                        // tabs their full width before sharing any spare space.
                        .frame(minWidth: 44, maxWidth: viewport, minHeight: 44)
                        .fixedSize()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(alignment: .bottom) {
                            if active {
                                if style == .section { Capsule().fill(Theme.primary).frame(height: 3) }
                                else { Capsule().fill(Theme.card).padding(2) }
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .id(value)
            }
        }
    }
}

private struct AdaptivePickerStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    @ViewBuilder func body(content: Content) -> some View {
        if textSize >= .xLarge {
            content.pickerStyle(.menu)
                .frame(minHeight: 44)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

extension View {
    /// Form field choices only. Screen navigation uses SectionTabs.
    func adaptivePickerStyle() -> some View {
        modifier(AdaptivePickerStyle())
    }
}

/// A compact UIDatePicker can be wider than the entire form row at large
/// sizes. Present the same bounded picker in a calendar with a wrapping label.
struct AdaptiveDatePicker: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject private var i18n: I18nStore
    @State private var showingCalendar = false
    private let title: LocalizedStringKey
    @Binding private var selection: Date
    private let range: ClosedRange<Date>
    private let components: DatePickerComponents

    init(_ title: String, selection: Binding<Date>, in range: ClosedRange<Date> = Date.distantPast...Date.distantFuture,
         displayedComponents: DatePickerComponents) {
        self.title = LocalizedStringKey(title)
        self._selection = selection
        self.range = range
        self.components = displayedComponents
    }

    init(_ title: String, selection: Binding<Date>, in range: PartialRangeThrough<Date>,
         displayedComponents: DatePickerComponents) {
        self.init(title, selection: selection, in: Date.distantPast...range.upperBound,
                  displayedComponents: displayedComponents)
    }

    private var picker: some View {
        DatePicker(title, selection: $selection, in: range, displayedComponents: components)
    }

    var body: some View {
        if textSize < .xxLarge {
            picker
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(title).accessibilityHidden(true)
                Button {
                    showingCalendar = true
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(selection, style: .date)
                        if components.contains(.hourAndMinute) {
                            Text(selection, style: .time)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(selection, style: .date) + (components.contains(.hourAndMinute)
                    ? Text(" ") + Text(selection, style: .time) : Text("")))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sheet(isPresented: $showingCalendar) {
                NavigationStack {
                    ScrollView {
                        picker.datePickerStyle(.graphical)
                            .labelsHidden()
                            .frame(maxWidth: 500)
                    }
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(i18n.t("common.done")) { showingCalendar = false }
                        }
                    }
                }
            }
        }
    }
}

/// Center a short status on screen, but keep its actions reachable on a
/// short screen or when a translated message wraps to many lines.
struct CenteredScrollContent<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content()
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                content().frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LoadingView: View {
    let label: String

    var body: some View {
        VStack(spacing: Theme.Space.md) {
            ProgressView()
            Text(LocalizedStringKey(label))
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

struct PrimaryButton: View {
    let title: String
    var loading = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if loading {
                    ProgressView()
                        .tint(Theme.primaryText)
                }

                Text(LocalizedStringKey(title))
                    .fontWeight(.semibold)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, Theme.Space.md)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(disabled ? Theme.border : Theme.primary)
            .foregroundStyle(disabled ? Theme.muted : Theme.primaryText)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        }
        .disabled(disabled || loading)
    }
}

struct SecondaryButton: View {
    let title: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(LocalizedStringKey(title))
                .fontWeight(.semibold)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 13)
                .padding(.horizontal, Theme.Space.md)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Theme.card)
                .foregroundStyle(disabled ? Theme.muted : Theme.text)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .stroke(Theme.border)
                )
        }
        .disabled(disabled)
    }
}

struct LanguageMenuButton: View {
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        Menu {
            ForEach(AppLanguage.allCases) { language in
                Button {
                    i18n.setLanguage(language)
                } label: {
                    HStack {
                        Text(language.label)
                        if language == i18n.language {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: "globe")
                Text(i18n.language.shortLabel)
                Image(systemName: "chevron.down")
                    .font(.caption2)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, Theme.Space.md)
            .frame(minHeight: 44)
            .background(Theme.card)
            .overlay {
                Capsule().stroke(Theme.border)
            }
            .clipShape(Capsule())
        }
        .accessibilityLabel(i18n.t("profile.language"))
        .accessibilityValue(i18n.language.label)
    }
}

struct AppTextField: View {
    let label: String
    @Binding var text: String
    var placeholder = ""
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType?
    var secure = false
    var disabled = false
    var highlighted = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(LocalizedStringKey(label))
                .font(.footnote)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.text)
                .accessibilityHidden(true)

            if secure {
                SecureField(LocalizedStringKey(placeholder), text: $text)
                    .textContentType(textContentType)
                    .disabled(disabled)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(Text(LocalizedStringKey(label)))
                    .fieldChrome(highlighted: highlighted)
            } else {
                TextField(LocalizedStringKey(label), text: $text, prompt: prompt)
                    .keyboardType(keyboardType)
                    .textContentType(textContentType)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(disabled)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(Text(LocalizedStringKey(label)))
                    .fieldChrome(highlighted: highlighted)
            }
        }
    }

    private var prompt: Text {
        // LocalizedStringKey would render email and URL examples as links.
        if keyboardType == .emailAddress || keyboardType == .URL {
            return Text(verbatim: placeholder)
        }
        return Text(LocalizedStringKey(placeholder))
    }
}

struct AddressLookupFields: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var postalCode: String
    @Binding var state: String
    @Binding var city: String
    @Binding var county: String

    @State private var lookupStatus: String?
    @State private var candidates: [ZipCandidate] = []
    @State private var pickingCounty = false

    var body: some View {
        Group {
            AdaptiveStack(stacked: textSize >= .xxLarge) {
                TextField("ZIP", text: $postalCode)
                    .keyboardType(.numberPad)
                    .textContentType(.postalCode)
                    .onChange(of: postalCode) { _, value in
                        let digits = String(value.filter(\.isNumber).prefix(5))
                        if digits != value {
                            postalCode = digits
                        }
                    }

                TextField("State", text: $state)
                    .textInputAutocapitalization(.characters)
                    .onChange(of: state) { _, value in
                        state = String(value.uppercased().prefix(2))
                    }

                Button("Lookup") {
                    Task { await lookupZip() }
                }
                .buttonStyle(.borderless)
                .disabled(postalCode.count != 5)
            }

            TextField("City", text: $city)
                .textInputAutocapitalization(.words)
            TextField("County", text: $county)
                .textInputAutocapitalization(.words)

            if let lookupStatus {
                Text(lookupStatus)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
        }
        .confirmationDialog("Choose county", isPresented: $pickingCounty, titleVisibility: .visible) {
            ForEach(candidates) { candidate in
                Button("\(candidate.county) - \(candidate.city) (\(String(format: "%.1f", candidate.sharePct))%)") {
                    apply(candidate)
                }
            }
        } message: {
            Text("This ZIP crosses county lines. Pick the customer location.")
        }
    }

    @MainActor
    private func lookupZip() async {
        lookupStatus = "Looking up ZIP..."
        do {
            let result = try await ZipLocationsAPI().lookup(
                postalCode: postalCode,
                state: state.nilIfBlank ?? "GA"
            )
            candidates = result.candidates
            guard let first = result.candidates.first else {
                lookupStatus = "No match found. You can enter city and county manually."
                return
            }

            apply(first)
            lookupStatus = result.candidates.count > 1
                ? "ZIP has multiple county matches. Confirm the county."
                : "City and county filled from ZIP."
            if result.candidates.count > 1 {
                pickingCounty = true
            }
        } catch {
            lookupStatus = (error as? LocalizedError)?.errorDescription ?? "Could not look up ZIP."
        }
    }

    private func apply(_ candidate: ZipCandidate) {
        postalCode = candidate.postalCode
        state = candidate.state
        city = candidate.city
        county = candidate.county
    }
}

private extension View {
    func fieldChrome(highlighted: Bool) -> some View {
        self
            .padding(.horizontal, Theme.Space.md)
            .padding(.vertical, Theme.Space.sm)
            .frame(minHeight: 48)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .strokeBorder(highlighted ? Theme.primary : Theme.border, lineWidth: highlighted ? 2 : 1)
            )
    }
}

struct AvatarButton: View {
    let name: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Profile", systemImage: "person.crop.circle")
        }
        .accessibilityValue(name ?? "")
    }
}

struct PlaceholderScreen: View {
    let title: String
    var blurb: String?

    var body: some View {
        CenteredScrollContent {
            VStack(spacing: Theme.Space.md) {
                Image(systemName: "iphone")
                    .font(.largeTitle.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .accessibilityHidden(true)

                Text(LocalizedStringKey(title))
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundStyle(Theme.text)

                Text(LocalizedStringKey(blurb ?? "Coming soon to mobile. This module is available on the web app today."))
                    .font(.body)
                    .foregroundStyle(Theme.muted)
            }
            .multilineTextAlignment(.center)
            .padding(Theme.Space.xl)
        }
        .background(Theme.background)
    }
}

struct ModuleScreen: View {
    @EnvironmentObject private var i18n: I18nStore

    let destination: Destination

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.lg) {
            Label(destination.localizedTitle(using: i18n), systemImage: destination.systemImage)
                .font(.title2)
                .fontWeight(.bold)
                .foregroundStyle(Theme.text)

            Text("Native screen scaffold")
                .font(.headline)
                .foregroundStyle(Theme.text)

            Text("This SwiftUI screen replaces the React Native route for \(destination.title). Connect its list, form, and detail API calls as each module is migrated.")
                .foregroundStyle(Theme.muted)
                .lineSpacing(3)

            Spacer()
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }
}

struct AsyncContentView<Value, Content: View>: View {
    let load: () async throws -> Value
    let content: (Value) -> Content

    @Environment(\.locale) private var locale
    @State private var value: Value?
    @State private var errorMessage: String?
    @State private var loadTask: Task<Void, Never>?

    init(load: @escaping () async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.load = load
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            if let value {
                content(value)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let errorMessage {
                            refreshError(errorMessage)
                        }
                    }
            } else if let errorMessage, loadTask == nil {
                RetryView(message: errorMessage) { startLoad() }
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .onAppear {
            if value == nil && errorMessage == nil { startLoad() }
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
        .refreshable {
            await startLoad()?.value
        }
    }

    private func refreshError(_ message: String) -> some View {
        HStack(spacing: Theme.Space.md) {
            Label {
                Text(message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.danger)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry") { startLoad() }
                .buttonStyle(.bordered)
                .disabled(loadTask != nil)
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .background(Theme.card)
        .overlay(alignment: .bottom) { Divider() }
    }

    // Some loaders create payment intents. Share a single request between
    // appearance, pull-to-refresh, and explicit retries.
    @MainActor
    @discardableResult
    private func startLoad() -> Task<Void, Never>? {
        guard !Task.isCancelled else { return nil }
        if let loadTask { return loadTask }
        let task = Task {
            guard !Task.isCancelled else { return }
            do {
                let updated = try await load()
                guard !Task.isCancelled else { return }
                value = updated
                errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? String(localized: "Something went wrong.", locale: locale)
            }
            loadTask = nil
        }
        loadTask = task
        return task
    }
}

/// Keeps complete pairs of columns when space permits, avoiding an odd column
/// at the grid's center. Narrow windows and larger text can use a single column.
struct EvenColumnGrid<Content: View>: View {
    @ScaledMetric private var minimumColumnWidth: CGFloat
    @State private var columnCount = 1

    private let maximumColumns: Int
    private let horizontalSpacing: CGFloat
    private let verticalSpacing: CGFloat
    private let content: Content

    init(
        minimumColumnWidth: CGFloat,
        maximumColumns: Int = .max,
        horizontalSpacing: CGFloat = Theme.Space.md,
        verticalSpacing: CGFloat = Theme.Space.md,
        @ViewBuilder content: () -> Content
    ) {
        _minimumColumnWidth = ScaledMetric(wrappedValue: minimumColumnWidth, relativeTo: .body)
        self.maximumColumns = maximumColumns
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.content = content()
    }

    var body: some View {
        let column = GridItem(.flexible(minimum: 0), spacing: horizontalSpacing, alignment: .topLeading)
        let columns = Array(repeating: column, count: columnCount)
        LazyVGrid(columns: columns, alignment: .leading, spacing: verticalSpacing) {
            content
        }
        .onGeometryChange(for: Int.self) { proxy in
            let fitting = Int((proxy.size.width + horizontalSpacing) / (minimumColumnWidth + horizontalSpacing))
            let count = min(maximumColumns, fitting)
            return count > 1 ? count - count % 2 : 1
        } action: { count in
            columnCount = count
        }
    }
}

struct StatGrid: View {
    let stats: [(String, String)]

    var body: some View {
        EvenColumnGrid(minimumColumnWidth: 145) {
            ForEach(stats, id: \.0) { title, value in
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(LocalizedStringKey(title))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                    Text(value)
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundStyle(Theme.text)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Space.md)
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .stroke(Theme.border)
                )
            }
        }
    }
}

struct SectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(LocalizedStringKey(title))
            .font(.headline)
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RowLine: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let subtitle: String?
    let trailing: String?

    init(title: String, subtitle: String? = nil, trailing: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Space.md))
        layout {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(LocalizedStringKey(title))
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle, !subtitle.isEmpty {
                    Text(LocalizedStringKey(subtitle))
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let trailing, !trailing.isEmpty {
                Text(LocalizedStringKey(trailing))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.muted)
                    .monospacedDigit()
                    .multilineTextAlignment(stacked ? .leading : .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Theme.Space.xs)
        .accessibilityElement(children: .combine)
    }
}

/// Compact prev/next paging bar used under paginated lists (supplier profile
/// tabs, vendor activity lists). `label` is the plural noun ("costs"),
/// `singularLabel` the singular ("cost") for the "1 cost" case.
struct PagedFooter: View {
    let page: Int
    let totalPages: Int
    let total: Int
    let label: String
    let singularLabel: String
    let loading: Bool
    let onPrev: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.md) {
            Button {
                onPrev()
            } label: {
                Image(systemName: "chevron.backward")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Previous page")
            .disabled(page <= 1 || loading)

            VStack(spacing: 2) {
                Text("Page \(page) of \(totalPages)")
                    .font(.footnote)
                    .fontWeight(.semibold)
                Text("\(total) \(total == 1 ? singularLabel : label)")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .accessibilityElement(children: .combine)

            Button {
                onNext()
            } label: {
                Image(systemName: "chevron.forward")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Next page")
            .disabled(page >= totalPages || loading)
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .background(Theme.card)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .top)
        .buttonStyle(.borderless)
    }
}

/// Small red error line shown under a list that already has data when a page
/// load fails, so paging failures are never silent.
struct InlineErrorText: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(Theme.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Space.md)
            .padding(.vertical, Theme.Space.sm)
    }
}

extension EnvironmentValues {
    var scrollListControls: Bool {
        verticalSizeClass == .compact || dynamicTypeSize >= .xxLarge
    }
}

/// Keep filters and paging controls reachable without pinning them over the
/// entire results area on short screens or when text needs more space.
struct AdaptiveFilterList<Filters: View, Rows: View, Footer: View>: View {
    @Environment(\.scrollListControls) private var scrollControls
    @State private var listRevision = 0

    private let page: Int?
    private let onRefresh: @MainActor @Sendable () async -> Void
    private let filters: Filters
    private let rows: Rows
    private let footer: Footer

    init(
        page: Int? = nil,
        onRefresh: @escaping @MainActor @Sendable () async -> Void,
        @ViewBuilder filters: () -> Filters,
        @ViewBuilder rows: () -> Rows,
        @ViewBuilder footer: () -> Footer = { EmptyView() }
    ) {
        self.page = page
        self.onRefresh = onRefresh
        self.filters = filters()
        self.rows = rows()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            if !scrollControls { filters }
            List {
                if scrollControls {
                    filters
                        .buttonStyle(.borderless)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Theme.background)
                }
                rows
                if scrollControls {
                    footer
                        .buttonStyle(.borderless)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            // Only the results list should install a refresh control. A pinned
            // horizontal filter bar can otherwise scroll its labels out of view.
            .refreshable { await onRefresh() }
            .scrollDismissesKeyboard(.interactively)
            // Start a new page at the top. Clearing results while typing must
            // preserve the identity of the search field and its keyboard.
            .id(listRevision)
            .onChange(of: page) { previous, next in
                if previous != nil, next != nil { listRevision += 1 }
            }
            if !scrollControls { footer }
        }
    }
}
