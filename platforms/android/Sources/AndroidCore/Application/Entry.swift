internal import AndroidC

extension AndroidRegistration {
    static var initial: AndroidRegistration? {
        AndroidRegistration { bitmeadow_application_main() }
    }
}
