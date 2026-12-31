import AppKit
import RailgunCore
import SwiftUI

/// 一覧の 1 行。どの機能もこの形に変換して表示する。
struct Item: Identifiable {
    var id: String
    var title: String
    /// 画面には出さない検索用の別名
    var keywords = ""
    var subtitle = ""
    var accessory = ""
    /// 右端に色付きで出す状態
    var status: ItemStatus?
    var icon: ItemIcon
    var section = ""
    /// 終わった予定など、暗く表示する項目
    var isDimmed = false
    var detail: ItemDetail?
    /// 検索欄の横で入力する値（引数を持つスクリプトのみ）
    var arguments: [ScriptCommand.Argument] = []
    var alias: String?
    var hotkey: Hotkey?
    /// ホットキーから実行するとき、ランチャーをどう扱うか
    var presentation = Presentation.none
    /// 先頭の操作で続きの画面に進む項目。Tab でも進める
    var opensScreen = false
    /// 先頭が ⏎、2 番目が ⌘⏎ で実行される
    var actions: [ItemAction]
}

struct ItemStatus {
    var label: String
    var symbol: String
    var color: Color
}

enum Presentation {
    /// 表示せずに実行する
    case none
    /// 最初の画面から実行して、続きの画面を表示する
    case window
    /// この画面を直接開く
    case screen(LauncherModel.Screen)
}

enum ItemIcon {
    case symbol(String, Color)
    case file(String)
    case emoji(String)
    case image(URL)
}

struct ItemDetail {
    var text = ""
    var imageURL: URL?
    /// 中身をプレビューするファイル
    var files: [URL] = []
    var isMonospaced = false
    var word: DictionaryWord?
    /// 中身を読み込んでプレビューするタブ
    var tab: (tab: OpenTab, app: TabApp)?
    var metadata: [(label: String, value: String)] = []
}

struct ItemAction {
    var title: String
    /// ⌘ と組み合わせるキー
    var key: Character?
    var isDestructive = false
    var perform: () -> Void

    init(_ title: String, key: Character? = nil, isDestructive: Bool = false, perform: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.isDestructive = isDestructive
        self.perform = perform
    }
}

/// 記号のアイコンに使う色。アプリのアイコンの赤に合わせて彩度を抑える。
/// 地の色に合わせて、ライトモードでは濃く、ダークモードでは明るくする。
extension Color {
    static let iconRed = Color(light: 0xB8443A, dark: 0xE37366)
    static let iconAmber = Color(light: 0x9A6412, dark: 0xE6B06B)
    static let iconGreen = Color(light: 0x2F7D4B, dark: 0x87C799)
    static let iconBlue = Color(light: 0x2C6CA8, dark: 0x7DB3E8)
    static let iconViolet = Color(light: 0x7049B0, dark: 0xB59CE6)
    static let iconGray = Color(light: 0x5E5A5A, dark: 0xC7C4C4)
    /// 記号の地。上から下へのグラデーションにする
    static let iconBackgroundTop = Color(light: 0xFFFFFF, dark: 0x3D3636)
    static let iconBackgroundBottom = Color(light: 0xEFECEC, dark: 0x1C1717)
    static let iconBorder = Color(nsColor: NSColor(name: nil) {
        $0.isDark ? .white.withAlphaComponent(0.14) : .black.withAlphaComponent(0.12)
    })

    /// OS の外観に合わせて切り替わる色。
    private init(light: Int, dark: Int) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

private extension NSAppearance {
    nonisolated var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
