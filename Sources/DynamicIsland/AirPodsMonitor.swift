import Foundation

/// بطارية سماعات البلوتوث (AirPods وغيرها) — من system_profiler.
struct HeadphoneBattery: Equatable {
    var name: String
    var symbol: String
    var left: Int? = nil
    var right: Int? = nil
    var caseLevel: Int? = nil
    var main: Int? = nil
    /// تنبيه انفصال
    var disconnected = false

    /// نسبة السماعات (أقل وحدة من الثنتين، أو البطارية الوحيدة)
    var buds: Int? {
        switch (left, right) {
        case let (l?, r?): return min(l, r)
        case let (l?, nil): return l
        case let (nil, r?): return r
        default: return main
        }
    }
}

enum AirPodsMonitor {
    /// يقرا البطارية لجهاز متصل اسمه يطابق (يرجع على الـ main thread)
    static func battery(forDeviceNamed name: String, symbol: String, completion: @escaping (HeadphoneBattery?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            p.arguments = ["SPBluetoothDataType", "-json"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            var result: HeadphoneBattery?
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                result = parse(data, name: name, symbol: symbol)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func level(_ v: Any?) -> Int? {
        guard let s = v as? String else { return nil }
        return Int(s.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces))
    }

    private static func parse(_ data: Data, name: String, symbol: String) -> HeadphoneBattery? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        for block in blocks {
            for dev in (block["device_connected"] as? [[String: Any]]) ?? [] {
                for (devName, info) in dev {
                    guard let info = info as? [String: Any],
                          devName == name || name.localizedCaseInsensitiveContains(devName)
                            || devName.localizedCaseInsensitiveContains(name) else { continue }
                    let b = HeadphoneBattery(name: devName, symbol: symbol,
                                             left: level(info["device_batteryLevelLeft"]),
                                             right: level(info["device_batteryLevelRight"]),
                                             caseLevel: level(info["device_batteryLevelCase"]),
                                             main: level(info["device_batteryLevelMain"]))
                    return (b.buds == nil && b.caseLevel == nil) ? nil : b
                }
            }
        }
        return nil
    }
}
