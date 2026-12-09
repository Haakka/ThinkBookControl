import Carbon
import Foundation

final class HotkeyManager {
    private static let signature: FourCharCode = 0x54424354 // 'TBCT'

    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [HotkeyAction: EventHotKeyRef] = [:]
    private let onTrigger: (HotkeyAction) -> Void

    private(set) var registrationErrors: [HotkeyAction: String] = [:]

    init(onTrigger: @escaping (HotkeyAction) -> Void) {
        self.onTrigger = onTrigger
    }

    deinit {
        unregisterAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    @discardableResult
    func configure(enabled: Bool, bindings: [String: HotkeyShortcut]) -> [HotkeyAction: String] {
        unregisterAll()
        registrationErrors.removeAll()
        guard enabled else { return [:] }

        installHandlerIfNeeded()

        for action in HotkeyAction.allCases {
            let shortcut = bindings[action.rawValue] ?? action.defaultShortcut
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.carbonID)
            let status = RegisterEventHotKey(
                shortcut.keyCode,
                shortcut.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )
            if status == noErr, let hotKeyRef {
                registeredRefs[action] = hotKeyRef
            } else if status == OSStatus(eventHotKeyExistsErr) {
                registrationErrors[action] = "快捷键 \(shortcut.displayString) 已被其他应用或系统占用"
            } else {
                registrationErrors[action] = "注册失败 (OSStatus \(status))"
            }
        }
        return registrationErrors
    }

    func unregisterAll() {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == HotkeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                if let action = HotkeyAction(carbonID: hotKeyID.id) {
                    DispatchQueue.main.async {
                        manager.onTrigger(action)
                    }
                }
                return noErr
            },
            1,
            &eventSpec,
            userData,
            &eventHandlerRef
        )
    }
}
