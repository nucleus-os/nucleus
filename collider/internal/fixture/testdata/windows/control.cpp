static int result;
extern "C" void swiftControl();
extern "C" void recordResult() { result = 37; }
extern "C" int entry() {
    swiftControl();
    return result;
}
