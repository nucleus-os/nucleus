// Freestanding compiler control. Does not import the Swift standard library.
@_silgen_name("recordResult")
func recordResult()

@_silgen_name("swiftControl")
public func swiftControl() {
    recordResult()
}
