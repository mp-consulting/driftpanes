import CoreGraphics
import DriftCore
import Foundation

/// Copy and paste between this Mac and one other. Text and pictures go along at once. Files are copied over first:
/// small ones as soon as the user moves into a remote window, larger ones when they press ⌘V there.
final class SharedClipboard {
    private struct Outgoing {
        var files: [URL]
        /// The answer to it makes the files ready to paste there.
        var transfer: (id: UInt32, task: Task<Void, Never>)?
        var isReady = false
        /// The user has pressed ⌘V, and wants to know how it goes.
        var isAwaited = false
        /// Waits for ⌘V.
        var isLarge = false
    }

    private let clipboard: Clipboard
    private let files: FileTransfers
    private var peer: PeerConnection?
    private var outgoing: Outgoing? { didSet { if outgoing == nil { heldPaste = [] } } }
    /// ⌘V, kept until the files are there.
    private var heldPaste: [KeyInput] = []
    private var incoming: UInt32?
    /// Agents before version 11 can't do it.
    var takesFiles = false
    /// Tells the user what's going on, in the window they use. `nil` takes it away again.
    var show: (_ note: String?) -> Void = { _ in }

    init(_ clipboard: Clipboard, files: FileTransfers) {
        self.clipboard = clipboard
        self.files = files
    }

    /// `nil` when disconnected.
    func use(_ peer: PeerConnection?) {
        self.peer = peer
        outgoing?.transfer?.task.cancel()
        outgoing = nil
        incoming = nil
        takesFiles = false
    }

    // MARK: To the other Mac

    /// The user moved into a remote window. Nothing is sent before that.
    func entered() {
        lookForCopy()
        guard let outgoing, takesFiles, !outgoing.isLarge, !outgoing.isReady, outgoing.transfer == nil else { return }
        let copied = outgoing.files
        Task {
            // What can't be read is reported once the user wants to paste it.
            let isSmall = (try? await FileSender.size(ofCopied: copied)).map { $0 <= CopiedFiles.smallSize } ?? false
            guard self.outgoing?.files == copied else { return }
            if isSmall { send() } else { self.outgoing?.isLarge = true }
        }
    }

    private func lookForCopy() {
        guard let change = clipboard.change() else { return }
        dropOutgoing()
        dropIncoming()
        switch change {
        case .content(let content): peer?.send(.clipboard(content))
        case .files(let copied):
            outgoing = Outgoing(files: copied)
            // Until they are there, and so that nothing older gets pasted.
            peer?.send(.clipboard(ClipboardContent(text: CopiedFiles.names(of: copied))))
        case .notShared: break
        }
    }

    /// Something newer was copied, here or there.
    private func dropOutgoing() {
        guard let old = outgoing else { return }
        outgoing = nil
        old.transfer?.task.cancel()
        if old.isAwaited { show(nil) }
    }

    private func dropIncoming() {
        guard incoming != nil else { return }
        incoming = nil
        show(nil)
    }

    /// Returns true for a ⌘V that has to wait for its files. It goes out once they are there, unless the user has gone on by then:
    /// the paste would end up in the middle of something else.
    func holds(_ message: ClientMessage) -> Bool {
        switch message {
        case .key(let key) where key.isPaste:
            lookForCopy()
            guard takesFiles, let outgoing, !outgoing.isReady else { return false }
            heldPaste = [key]
            self.outgoing?.isAwaited = true
            if outgoing.transfer == nil { send() }
            show("Copying…")
            return true
        case .key(let key) where !key.isDown && heldPaste.first?.keyCode == key.keyCode:
            heldPaste.append(key)
            return true
        case .key(let key) where key.isCopy: dropOutgoing() // The other Mac tells about it too late for a quick ⌘V.
        case .key(let key) where key.isDown && !key.isModifier: heldPaste = []
        case .mouse(let input) where input.phase == .down: heldPaste = []
        default: break
        }
        return false
    }

    private func send() {
        guard let copied = outgoing?.files, outgoing?.transfer == nil, outgoing?.isReady == false else { return }
        let transfer = files.copy(copied) { [weak self] id in
            self?.outgoing?.transfer?.id == id
        } progress: { [weak self] id, part in
            guard let self, let outgoing, outgoing.transfer?.id == id else { return }
            if outgoing.isAwaited { show(Self.note("Copying…", part)) }
        } done: { [weak self] id, problem in
            guard let self, outgoing?.transfer?.id == id else { return }
            let wasAwaited = outgoing?.isAwaited == true
            outgoing?.isAwaited = false
            outgoing?.transfer = nil
            outgoing?.isReady = problem == nil
            let paste = heldPaste
            heldPaste = []
            if let problem {
                show(nil)
                // Nobody asked for it yet. ⌘V tries again.
                if wasAwaited { files.onProblem("The files couldn't be copied. \(problem)") }
            } else {
                paste.forEach { self.peer?.send(.key($0)) }
                if wasAwaited { show(paste.isEmpty ? "Ready to paste" : nil) }
            }
        }
        outgoing?.transfer = transfer
    }

    // MARK: From the other Mac

    func received(_ content: ClipboardContent) {
        copiedPrivately()
        clipboard.write(content)
    }

    /// The other Mac has something newer to paste.
    func copiedPrivately() {
        dropOutgoing()
        dropIncoming()
    }

    /// Files were copied there. They come here right away, since the Finder can only paste what exists.
    func filesCopied(_ id: UInt32, names: [String], size: Int64?) {
        copiedPrivately()
        incoming = id
        let written = clipboard.write(ClipboardContent(text: names.joined(separator: "\n")))
        guard let size, size <= CopiedFiles.maximumSize else {
            return show("Too much to paste here. Drag it out instead.")
        }
        let start = ContinuousClock.now
        Task {
            var isShown = false
            defer { if isShown, incoming == id { show(nil) } }
            do {
                let copied = try await files.fetchCopy(id) { part in
                    // Most are here before anyone could read it.
                    guard self.incoming == id, start.duration(to: .now) > .milliseconds(300) else { return }
                    isShown = true
                    self.show(Self.note("Copying to this Mac…", part))
                }
                // Something else may have been copied meanwhile, here or there.
                guard incoming == id, clipboard.isUnchanged(since: written) else { return CopiedFiles.remove(copied) }
                clipboard.write(copied)
            } catch {
                guard incoming == id, peer != nil else { return }
                files.onProblem("The copied files couldn't be fetched. \(error.localizedDescription)")
            }
        }
    }

    private static func note(_ text: String, _ part: Double) -> String { "\(text) \(Int(part * 100))%" }
}

extension KeyInput {
    /// Also with ⇧ or ⌥, which apps use for other kinds of pasting.
    fileprivate var isPaste: Bool { isCommand("v") }
    fileprivate var isCopy: Bool { isCommand("c") || isCommand("x") }

    private func isCommand(_ letter: String) -> Bool {
        let flags = CGEventFlags(rawValue: modifiers)
        return isDown && flags.contains(.maskCommand) && !flags.contains(.maskControl) && characters?.lowercased() == letter
    }
    fileprivate var isModifier: Bool { (54...63).contains(keyCode) }
}
