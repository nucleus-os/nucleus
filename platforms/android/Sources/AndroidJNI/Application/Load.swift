/// JVM load negotiation never constructs the application.
@c
public func JNI_OnLoad(_ vm: UnsafeMutableRawPointer?, _ reserved: UnsafeMutableRawPointer?)
    -> Int32
{
    JNI_VERSION_1_6
}
