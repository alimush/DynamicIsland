import Foundation
import IOKit.ps

/// يقرا حالة البطارية من IOKit ويتنبه فوراً لما يتوصل/ينفصل الشاحن.
final class BatteryMonitor: ObservableObject {
    @Published private(set) var level: Int = 100
    @Published private(set) var isCharging = false
    @Published private(set) var isPluggedIn = false
    @Published private(set) var hasBattery = false

    var onPluggedChange: ((Bool) -> Void)?
    /// البطارية نزلت تحت ٢٠٪ أو ١٠٪ (مرة وحدة لكل حد)
    var onLow: ((Int) -> Void)?
    /// اكتمل الشحن ١٠٠٪
    var onFull: (() -> Void)?
    private var warnedAt: Int? = nil
    private var announcedFull = false

    private var runLoopSource: CFRunLoopSource?
    private var timer: Timer?

    init() {
        refresh(notify: false)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue().refresh(notify: true)
        }, ctx)?.takeRetainedValue() {
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
        // احتياط لو فات إشعار
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh(notify: true)
        }
    }

    func refresh(notify: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }

            let current = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maxCap = max(desc[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            let plugged = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let charging = desc[kIOPSIsChargingKey] as? Bool ?? false

            let wasPlugged = isPluggedIn
            hasBattery = true
            level = Int((Double(current) / Double(maxCap) * 100).rounded())
            isCharging = charging
            isPluggedIn = plugged

            if notify && plugged != wasPlugged { onPluggedChange?(plugged) }

            // تنبيه البطارية الضعيفة (مرة عند ٢٠ ومرة عند ١٠)
            if plugged {
                warnedAt = nil
            } else if notify, let threshold = [10, 20].first(where: { level <= $0 }), warnedAt.map({ threshold < $0 }) ?? true {
                warnedAt = threshold
                onLow?(level)
            }
            // اكتمل الشحن
            if plugged && level >= 100 {
                if notify && !announcedFull { announcedFull = true; onFull?() }
                if !notify { announcedFull = true }
            } else if level < 95 {
                announcedFull = false
            }
            return
        }
    }
}
