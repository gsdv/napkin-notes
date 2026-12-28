import Carbon.HIToolbox

/// A system-wide keyboard shortcut that works whichever app is in front.
/// Carbon's hot keys need no Accessibility permission, unlike event taps or global monitors.
@MainActor
enum GlobalHotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var refs: [UInt32: EventHotKeyRef] = [:]
    private static var handlerInstalled = false
    private static let signature: OSType = 0x4E61_704E // "NapN"

    /// Registers `keyCode` (a `kVK_` constant) with Carbon `modifiers` (`cmdKey | …`).
    /// Registering the same `id` again replaces its action. Fails quietly if another app
    /// already holds the combination.
    static func register(id: UInt32, keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        installHandler()
        actions[id] = action
        guard refs[id] == nil else { return }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers),
                                         EventHotKeyID(signature: signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { refs[id] = ref }
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == GlobalHotKey.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let id = hotKeyID.id
            // Carbon calls this on the main thread, from the app's event loop.
            MainActor.assumeIsolated { GlobalHotKey.actions[id]?() }
            return noErr
        }, 1, &type, nil, nil)
    }
}
