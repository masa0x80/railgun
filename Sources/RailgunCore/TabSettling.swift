/// 一定の間隔で受け取る題名から、タブが変わって落ち着いたときを見つける。
public struct TabSettling {
    /// 読み込み中の画面や、通り過ぎただけのタブを避けるため、同じ題名がこの回数続くのを待つ
    private static let requiredCount = 3
    private var title: String?
    private var count = 0

    public init() {}

    /// 落ち着いたときに 1 回だけ true を返す。
    public mutating func settles(with title: String?) -> Bool {
        if title != self.title { (self.title, count) = (title, 0) }
        guard title != nil, count < Self.requiredCount else { return false }
        count += 1
        return count == Self.requiredCount
    }
}
