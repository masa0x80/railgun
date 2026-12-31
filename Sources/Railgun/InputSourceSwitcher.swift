import Carbon.HIToolbox

/// ランチャーを開いている間だけ、英字の入力に切り替える。入力ソースは ID で表す。
final class InputSourceSwitcher {
    var current: () -> String? = { id(TISCopyCurrentKeyboardInputSource()) }
    /// 最後に使った英字の入力。すでに英字なら current と同じになる
    var ascii: () -> String? = { id(TISCopyCurrentASCIICapableKeyboardInputSource()) }
    var select: (String) -> Void = { id in
        let sources = TISCreateInputSourceList([kTISPropertyInputSourceID: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource]
        if let source = sources?.first { TISSelectInputSource(source) }
    }
    private var switched: (from: String, to: String)?

    func useASCII() {
        guard let from = current(), let to = ascii(), from != to else { return }
        switched = (from, to)
        select(to)
    }

    /// 開いている間に自分で切り替えていたら、そのままにする。
    func restore() {
        guard let switched else { return }
        self.switched = nil
        if current() == switched.to { select(switched.from) }
    }

    private static func id(_ source: Unmanaged<TISInputSource>?) -> String? {
        guard let source = source?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
}
