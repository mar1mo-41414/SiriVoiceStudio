import StudioCore

/// 画面に出す設定項目。
struct SettingItem: Identifiable {
    let name: String, path: WritableKeyPath<SpeechSettings, Double?>
    /// スライダーの範囲と、数値で入力できる範囲(エンジンの制限)。
    let slider: ClosedRange<Double>, limits: ClosedRange<Double>, step: Double
    /// どこにも指定が無いときの値。無音は「自動」なので nil。
    let standard: Double?
    let unit: String
    var id: String { name }

    static let all = [
        SettingItem(name: "速度", path: \.rate, slider: 0.5...2, limits: 0.25...4, step: 0.05, standard: 1, unit: "倍"),
        SettingItem(name: "音程", path: \.pitch, slider: 0.5...2, limits: 0.5...2, step: 0.05, standard: 1, unit: "倍"),
        SettingItem(name: "音量", path: \.volume, slider: 0...2, limits: 0...4, step: 0.05, standard: 1, unit: "倍"),
        SettingItem(name: "前の無音", path: \.preSilence, slider: 0...5, limits: 0...60, step: 0.1, standard: nil, unit: "秒"),
        SettingItem(name: "後の無音", path: \.postSilence, slider: 0...5, limits: 0...60, step: 0.1, standard: nil, unit: "秒"),
    ]
    /// 行と行の間隔。文字の範囲には付けられないので、ほかの項目とは分けて出す。
    static let gap = SettingItem(name: "次の行までの間隔", path: \.gapAfter, slider: 0...5, limits: 0...60, step: 0.1, standard: nil, unit: "秒")
}

extension SpeechSettings {
    /// 「速度 1.2倍・後の無音 0.5秒」のような短い説明。
    var summary: String {
        (SettingItem.all + [.gap]).compactMap { i in self[keyPath: i.path].map { "\(i.name) \($0.formatted(.number.precision(.fractionLength(0...2))))\(i.unit)" } }.joined(separator: "・")
    }
}
