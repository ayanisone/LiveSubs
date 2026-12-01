import Carbon
import Foundation

/// Global shortcuts (work while your DAW or player is in front; no Accessibility permission needed).
///   ⌥⇧L  start / stop listening
///   ⌥⇧C  show / hide captions
enum HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef?] = []
    private static var installed = false

    static func register(key: Int, id: UInt32, _ handler: @escaping () -> Void) {
        actions[id] = handler
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                var hk = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &hk)
                if status == noErr {
                    let id = hk.id
                    DispatchQueue.main.async { HotKey.actions[id]?() }
                }
                return noErr
            }, 1, &spec, nil, nil)
        }
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4C534253), id: id)   // 'LSBS'
        RegisterEventHotKey(UInt32(key), UInt32(optionKey | shiftKey), hkID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}
