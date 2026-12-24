import Foundation

enum InterfaceLanguage:String,CaseIterable {
    case system, chinese="zh-Hans", english="en"

    func resolve(_ preferred:[String]) -> String {
        if self != .system {return rawValue}
        for identifier in preferred {
            let base=identifier.lowercased().split(whereSeparator:{$0=="-" || $0=="_"}).first
            if base=="zh" {return Self.chinese.rawValue}
            if base=="en" {return Self.english.rawValue}
        }
        return Self.english.rawValue
    }
    var name:String {
        switch self {
        case .system:return L("跟随系统")
        case .chinese:return "简体中文"
        case .english:return "English"
        }
    }
}

enum Translations {
    static let preference="ConsoleFlowLanguage"
    static var saved:InterfaceLanguage {
        InterfaceLanguage(rawValue:UserDefaults.standard.string(forKey:preference) ?? "") ?? .system
    }
    private static let selected=Mutex(saved.resolve(Locale.preferredLanguages))
    static var locale:Locale {Locale(identifier:selected.current)}
    private static let tables:[String:[String:String]] = {
        var result=[String:[String:String]]()
        for language in ["zh-Hans","en"] {
            guard let url=Bundle.main.resourceURL?.appendingPathComponent(language+".lproj/Localizable.strings"),
                  let data=try? Data(contentsOf:url),
                  let table=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:String] else {continue}
            result[language]=table
        }
        return result
    }()
    static func use(_ language:InterfaceLanguage){
        let resolved=language.resolve(Locale.preferredLanguages)
        selected.edit{$0=resolved}
    }
    static func text(_ key:String) ->String {tables[selected.current]?[key] ?? key}
    static func check()throws {
        let old=selected.current
        defer {selected.edit{$0=old}}
        guard let en=tables["en"],let zh=tables["zh-Hans"],en.count>=300,Set(en.keys)==Set(zh.keys),
              InterfaceLanguage.system.resolve(["zh-Hant-HK","en"])=="zh-Hans",
              InterfaceLanguage.system.resolve(["en-GB","zh-CN"])=="en",
              InterfaceLanguage.system.resolve(["fr-FR"])=="en" else {throw FlowError.reason("Missing translations or invalid locale fallback")}
        let spec=try NSRegularExpression(pattern:"%(?:ld|@|%)")
        func placeholders(_ text:String)->[String] {
            spec.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap{m in Range(m.range,in:text).map{String(text[$0])}}
        }
        for (key,value) in en {
            guard !value.isEmpty,placeholders(key)==placeholders(value) else {throw FlowError.reason("Bad translation: "+key)}
        }
        use(.english)
        guard L("自动测速")=="Benchmark",L("原帧丢失 %ld",2)=="Lost 2" else {throw FlowError.reason("English language check failed")}
        use(.chinese)
        guard L("自动测速")=="自动测速",L("原帧丢失 %ld",2)=="原帧丢失 2" else {throw FlowError.reason("Chinese language check failed")}
        print("PASS: language selection, format parameters and",en.count,"bilingual keys")
    }
}

func L(_ key:String,_ values:CVarArg...)->String {
    let text=Translations.text(key)
    return values.isEmpty ? text:String(format:text,arguments:values)
}
