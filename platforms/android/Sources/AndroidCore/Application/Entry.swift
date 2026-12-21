internal import AndroidC

extension AndroidRegistration {
    static var initial: AndroidRegistration? {
        AndroidRegistration { nucleus_application_main() }
    }
}
