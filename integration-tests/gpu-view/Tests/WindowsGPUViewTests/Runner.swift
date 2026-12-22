import Testing
import WinSDK
import WindowsHostC

/// The main thread waits as the Windows host does, for the main queue and for
/// window messages. An `async` main hangs now and then under Proton.
@main enum Runner {
    @MainActor static func main() {
        Task { await Testing.__swiftPMEntryPoint() as Never }
        var queue = unsafe _dispatch_get_main_queue_handle_4CF()
        while true {
            var message = unsafe MSG()
            while unsafe PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                unsafe DispatchMessageW(&message)
            }
            _dispatch_main_queue_callback_4CF(nil)
            _ = unsafe MsgWaitForMultipleObjectsEx(
                1, &queue, INFINITE, DWORD(QS_ALLINPUT), DWORD(MWMO_INPUTAVAILABLE))
        }
    }
}
