import Foundation

/// シェルから、起動中の Railgun に値の入力フォームを開いてもらうための通信。
/// `Railgun --request-input キーワード` で頼み、開いたかどうかを終了コードで返す。
enum InputRequest {
    nonisolated static let portName = "com.github.masa0x80.railgun.request-input"
    private nonisolated static let timeout: CFTimeInterval = 2
    private static var handler: (String) -> Bool = { _ in false }

    /// handler は、フォームを開いたら true を返す。
    static func listen(on name: String = portName, handler: @escaping (String) -> Bool) {
        self.handler = handler
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, inputRequestCallback, nil, nil) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, port, 0), .commonModes)
    }

    fileprivate static func handle(_ keyword: String) -> Bool { handler(keyword) }

    /// Railgun が動いていなければ false。
    nonisolated static func send(_ keyword: String, to name: String) -> Bool {
        guard let port = CFMessagePortCreateRemote(nil, name as CFString) else { return false }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(
            port, 0, Data(keyword.utf8) as CFData, timeout, timeout, CFRunLoopMode.defaultMode.rawValue, &reply)
        return status == kCFMessagePortSuccess && reply.map { ($0.takeRetainedValue() as Data) == Data([1]) } ?? false
    }
}

private nonisolated func inputRequestCallback(
    _: CFMessagePort?, _: Int32, data: CFData?, _: UnsafeMutableRawPointer?
) -> Unmanaged<CFData>? {
    let keyword = String(decoding: (data as Data?) ?? Data(), as: UTF8.self)
    // メインの実行ループに登録しているので、メインスレッドで届く
    let isOpened = MainActor.assumeIsolated { InputRequest.handle(keyword) }
    return Unmanaged.passRetained(Data([isOpened ? 1 : 0]) as CFData)
}
