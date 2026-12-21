#if os(Android)
import AndroidJNI
import AndroidCore
import CapeSolis
import ColorSwitch

/// Install the linked applications before the first Java host can be created.
@c
public func JNI_OnLoad(_ vm: UnsafeMutableRawPointer?, _ reserved: UnsafeMutableRawPointer?)
    -> Int32
{
    AndroidRegistration.install([
        "CapeSolis": AndroidRegistration(CapeSolis.registeredApplication(), probe: observeGuide),
        "ColorSwitch": AndroidRegistration(ColorSwitch.registeredApplication()),
    ])
    return JNI_VERSION_1_6
}
#endif
