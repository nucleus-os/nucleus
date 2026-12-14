import WinSDK

@main
struct WindowTest {
    static func main() {
        let instance = GetModuleHandleW(nil)
        let window = "STATIC".withCString(encodedAs: UTF16.self) { name in
            CreateWindowExW(
                0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 300, 200, nil, nil, instance, nil)
        }
        guard let window else { fatalError("CreateWindowExW failed \(GetLastError())") }
        _ = ShowWindow(window, SW_SHOW)
        var before = RECT()
        var after = RECT()
        precondition(GetClientRect(window, &before))
        precondition(MoveWindow(window, 0, 0, 420, 280, true))
        precondition(GetClientRect(window, &after))
        precondition(after.right - before.right == 120 && after.bottom - before.bottom == 80)
        _ = ShowWindow(window, SW_MINIMIZE)
        precondition(IsIconic(window))
        _ = ShowWindow(window, SW_RESTORE)
        precondition(!IsIconic(window))
        precondition(DestroyWindow(window))
        precondition(!IsWindow(window))
        print("Win32 lifecycle ok")
    }
}
