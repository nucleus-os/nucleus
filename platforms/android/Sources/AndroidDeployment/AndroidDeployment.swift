#if os(Android)
import AndroidJNI
import AndroidCore
import AndroidPresentation
import CapeSolis
import ColorSwitch
import PaintingVulkan

/// Install the linked applications before the first Java host can be created.
/// Graphite draws each, and the native renderer the same one by another name.
/// An application whose renderer cannot be made draws nothing.
@c
public func JNI_OnLoad(_ vm: UnsafeMutableRawPointer?, _ reserved: UnsafeMutableRawPointer?)
    -> Int32
{
    let native = WindowComposer { gpu, driver in VulkanFrameComposer(gpu, driver) }
    AndroidRegistration.install([
        "CapeSolis": AndroidRegistration(CapeSolis.registeredApplication, probe: observeGuide),
        "CapeSolisNative": AndroidRegistration(
            CapeSolis.registeredApplication, probe: observeGuide, composer: native),
        "ColorSwitch": AndroidRegistration(ColorSwitch.registeredApplication),
        "ColorSwitchNative": AndroidRegistration(
            ColorSwitch.registeredApplication, composer: native),
    ])
    return JNI_VERSION_1_6
}
#endif
