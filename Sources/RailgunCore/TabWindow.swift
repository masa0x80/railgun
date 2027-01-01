import CoreGraphics

/// タブを表示しているウインドウを、題名と位置で見分ける。
public enum TabWindow {
    /// 見つからないときと、取り違えるおそれがあるときは nil を返す。
    /// 題名には「ページの題名 - Vivaldi」のように、アプリやプロファイルの名前が付くことがある。
    public static func index(
        showing tabTitle: String, bounds: CGRect?, in windows: [(title: String?, frame: CGRect)], appName: String
    ) -> Int? {
        func normalized(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let title = normalized(tabTitle)
        let titles = windows.map { normalized($0.title ?? "") }
        func isPlaced(_ frame: CGRect) -> Bool {
            guard let bounds else { return false }
            return abs(frame.minX - bounds.minX) <= 2 && abs(frame.minY - bounds.minY) <= 2
                && abs(frame.width - bounds.width) <= 2 && abs(frame.height - bounds.height) <= 2
        }
        let placed: [Int] = windows.indices.filter { isPlaced(windows[$0].frame) }
        /// 複数あれば、位置も合うものに絞る
        func only(_ found: [Int]) -> Int? {
            if found.count == 1 { return found[0] }
            let both = found.filter(placed.contains)
            return both.count == 1 ? both[0] : nil
        }
        if !title.isEmpty {
            let exact = titles.indices.filter { [title, "\(title) - \(appName)", "\(title) — \(appName)"].contains(titles[$0]) }
            if !exact.isEmpty { return only(exact) }
            let similar = titles.indices.filter { titles[$0].hasPrefix(title + " ") || titles[$0].hasSuffix(" " + title) }
            if !similar.isEmpty { return only(similar) }
        }
        // 題名の付け方が違うアプリや設定でも、同じ位置にほかのウインドウがなければ分かる
        let titled = placed.filter { !titles[$0].isEmpty }
        return only(titled.isEmpty ? placed : titled)
    }
}
