#if os(macOS)
import Carbon

/// Raccourci clavier global (API Carbon, sans permission d'accessibilité).
final class HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var handlerInstalled = false

    private var ref: EventHotKeyRef?
    private let id: UInt32

    init(keyCode: UInt32, modifiers: UInt32, id: UInt32 = 1, action: @escaping () -> Void) {
        self.id = id
        HotKey.actions[id] = action
        HotKey.installHandlerIfNeeded()
        let hkID = EventHotKeyID(signature: OSType(0x5449_4459), id: id) // 'TIDY'
        RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        HotKey.actions[id] = nil
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            // Pas par la file principale : l'action ouvre un menu, qui la bloquerait jusqu'à sa fermeture.
            RunLoop.main.perform(inModes: [.common]) { HotKey.actions[hkID.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
#endif
