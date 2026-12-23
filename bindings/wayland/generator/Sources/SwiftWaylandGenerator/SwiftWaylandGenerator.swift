import Foundation  // FileHandle supplies generator diagnostics.
import SwiftSyntax
import SwiftSyntaxBuilder
import WaylandProtocolModel

#if canImport(FoundationXML)
import FoundationXML
#endif

// Emit native Swift server messages and libwayland client bindings from one XML closure.
// DEPENDENCY CLOSURE: a protocol's marshalling table can reference another protocol's
// interface (e.g. cursor-shape's set_shape takes a `zwp_tablet_tool_v2`), whose `wl_interface`
// symbol is *defined* by that other protocol's `-protocol.c`. Generating only the selected
// protocols then leaves an undefined symbol at link. So the generator computes the transitive
// closure: it indexes every protocol XML under the `--search-dir`s by the interfaces it
// defines, and pulls in the defining protocol for any referenced-but-undefined interface. Core
// wayland interfaces (wl_*) are defined by wayland.xml (always passed) and provided by
// libwayland-client. Collider runs wayland-scanner for the client bindings.
//
//   SwiftWaylandGen --mode server --types <types> <dispatch> <xml...>
//   SwiftWaylandGen --mode client --module <name> --dispatch <dispatch> <headers> <xml...>

enum Mode: String { case server, client }

package struct WaylandGeneratorDiagnostic: Error, Equatable, CustomStringConvertible {
    package let path: String
    package let context: String
    package let problem: String

    package init(path: String, context: String, problem: String) {
        self.path = path
        self.context = context
        self.problem = problem
    }

    package var description: String {
        "\(path): \(context): \(problem)"
    }
}

typealias WArg = WaylandArgument
typealias WMsg = WaylandMessage
typealias Iface = WaylandInterface
typealias Proto = WaylandProtocol

extension WaylandMessage {
    fileprivate var args: [WaylandArgument] {
        get { arguments }
        set { arguments = newValue }
    }
}

extension WaylandProtocol {
    fileprivate var defines: Set<String> {
        get { definedInterfaces }
        set { definedInterfaces = newValue }
    }

    fileprivate var references: Set<String> {
        get { referencedInterfaces }
        set { referencedInterfaces = newValue }
    }
}

private func parseProtocol(_ path: String) throws -> Proto {
    try WaylandProtocolParser.parse(path: path)
}

package enum SwiftWaylandGenerator {
    package static func run(arguments: [String]) throws {
        // ── Parse args: --mode X --module Y [--search-dir D...] <out_dir> <xml...> ───────
        var mode: Mode?
        var module: String?
        var searchDirs: [String] = []
        var positional: [String] = []
        var dispatchDir: String?
        var serverOnly = Set<String>()
        var typesDir: String?  // emit shared Swift protocol value types here
        var dispatchOnly: Set<String>?  // restrict dispatch emission to these interfaces
        var it = arguments.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--mode": mode = it.next().flatMap(Mode.init(rawValue:))
            case "--module": module = it.next()
            case "--search-dir": if let d = it.next() { searchDirs.append(d) }
            case "--dispatch": dispatchDir = it.next()
            case "--server-only": if let name = it.next() { serverOnly.insert(name) }
            case "--types": typesDir = it.next()
            case "--dispatch-only":
                dispatchOnly = it.next().map { Set($0.split(separator: ",").map(String.init)) }
            default: positional.append(a)
            }
        }
        guard let mode, mode == .server || (module != nil && dispatchDir != nil),
            positional.count >= 2
        else {
            FileHandle.standardError.write(
                "usage: SwiftWaylandGen --mode <server|client> [--module <name> --dispatch <dir>] [--search-dir <dir> ...] <out_dir> <xml...>\n"
                    .data(using: .utf8)!)
            exit(1)
        }
        let outDir = positional[0]
        let selected = try positional[1...].map(parseProtocol)

        // ── Index the search dirs (interface name → defining XML) and compute the closure ──
        let closure = try resolveClosure(
            selected: selected,
            searchDirectories: searchDirs)
        try validate(protocols: closure)

        let enumerationsByName: [String: (interface: Iface, enumeration: WaylandEnumeration)] =
            Dictionary(
                uniqueKeysWithValues: closure.flatMap { proto in
                    proto.interfaces.flatMap { interface in
                        interface.enumerations.map {
                            ("\(interface.name).\($0.name)", (interface, $0))
                        }
                    }
                })

        let cxxKeywordIdentifiers = [
            "namespace", "export", "import", "class", "new", "delete", "template",
            "operator", "this", "private", "public", "protected", "virtual",
            "friend", "typename", "register",
        ]
        if mode == .client, let module {
            let base = "wayland-client.h"
            let protoSuffix = "client-protocol.h"
            let guardMacro =
                module.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
                .reduce(into: "") { $0.append($1) } + "_H"

            var out = """
                /* Generated by SwiftWaylandGen (swiftpm/tools/SwiftWaylandGen). Do not edit.
                 *
                 * Façades over libwayland's own \(mode.rawValue) headers for declarations the Swift clang
                 * importer cannot express directly. This header adds interface-descriptor accessors,
                 * wl_fixed helpers, and first-party event tables whose
                 * callback fields carry Swift actor isolation.
                 *
                 * The included protocols are the selected set plus their transitive interface-dependency
                 * closure (e.g. cursor-shape pulls in tablet, whose interface it references).
                 */
                #ifndef \(guardMacro)
                #define \(guardMacro)

                #include <\(base)>


                """

            // Extension protocol glue (wayland-scanner output). Some protocols name a request, event or
            // argument with a C++ keyword — wlr-layer-shell's `namespace` param, xdg-foreign v1's `export` /
            // `import` requests — which the Swift clang importer (parsing under C++ interop) rejects. Neutralize
            // every C++-only keyword across these includes with scoped macros: the headers are valid C, so any
            // such token is an identifier, safe to rename here and #undef'd immediately after (a consumer of one
            // of those exact members uses the renamed `swift_wayland_wl_kw_<kw>` form).
            var emittedGuard = false
            for proto in closure where proto.name != "wayland" {
                if !emittedGuard {
                    for kw in cxxKeywordIdentifiers {
                        out += "#define \(kw) swift_wayland_wl_kw_\(kw)\n"
                    }
                    out += "\n"
                    emittedGuard = true
                }
                out += "#include \"\(proto.name)-\(protoSuffix)\"\n"
            }
            if emittedGuard {
                out += "\n"
                for kw in cxxKeywordIdentifiers { out += "#undef \(kw)\n" }
                out += "\n"
            }

            out += "#include <sys/eventfd.h>\n"

            out += "\n/* Variadic/macro façades: non-variadic signatures Swift can import. */\n"
            out += """
                /* wl_fixed_t <-> double. The wl_fixed_* inlines use a union type-pun the Swift clang
                 * importer may decline to import; these plain wrappers always do. */
                static inline wl_fixed_t swift_wayland_fixed_from_double(double d) { return wl_fixed_from_double(d); }
                static inline double swift_wayland_fixed_to_double(wl_fixed_t f) { return wl_fixed_to_double(f); }


                """
            out += """
                /* Listener installation uses the first-party annotated event tables emitted below.
                 * Their layout is the same callback-pointer array consumed by libwayland. */
                static inline int swift_wayland_client_install_listener(
                    struct wl_proxy *proxy, void *events, void *data) {
                    return wl_proxy_add_listener(proxy, (void (**)(void))events, data);
                }

                /* Non-variadic request façades generated from the selected XML. These keep
                 * Swift out of wayland-scanner inlines and cover core requests newer than the
                 * distribution's wayland-client-protocol.h. */

                """
            for proto in closure {
                for iface in proto.interfaces {
                    for (opcode, request) in iface.requests.enumerated() {
                        if iface.name == "wl_registry", request.name == "bind" {
                            continue
                        }
                        let typedNewID = request.args.first {
                            $0.type == "new_id" && $0.interface != nil
                        }
                        let returnType =
                            typedNewID == nil
                            ? "void"
                            : "struct wl_proxy *"
                        var parameters = ["struct wl_proxy *swift_wayland_proxy"]
                        for argument in request.args where argument.type != "new_id" {
                            let name = "swift_wayland_arg_\(argument.name)"
                            let type: String
                            switch argument.type {
                            case "int", "fd": type = "int32_t"
                            case "uint": type = "uint32_t"
                            case "fixed": type = "wl_fixed_t"
                            case "string": type = "const char *"
                            case "object": type = "struct wl_proxy *"
                            case "array": type = "struct wl_array *"
                            default:
                                fatalError(
                                    "unsupported client request argument type '\(argument.type)' in \(iface.name).\(request.name)"
                                )
                            }
                            parameters.append("\(type) \(name)")
                        }
                        let childInterface =
                            typedNewID
                            .flatMap(\.interface)
                            .map { "&\($0)_interface" }
                            ?? "NULL"
                        let flags =
                            request.isDestructor
                            ? "WL_MARSHAL_FLAG_DESTROY"
                            : "0"
                        let wireArguments = request.args.map { argument in
                            argument.type == "new_id"
                                ? "NULL"
                                : "swift_wayland_arg_\(argument.name)"
                        }
                        let suffix =
                            wireArguments.isEmpty
                            ? ""
                            : ", " + wireArguments.joined(separator: ", ")
                        let call = """
                            wl_proxy_marshal_flags(
                                    swift_wayland_proxy, \(opcode), \(childInterface),
                                    wl_proxy_get_version(swift_wayland_proxy), \(flags)\(suffix))
                            """
                        out += "static inline \(returnType)\n"
                        out += "swift_wayland_client_request_\(iface.name)_\(request.name)(\n"
                        out += "    \(parameters.joined(separator: ", "))\n) {\n"
                        if typedNewID != nil {
                            out += "    return \(call);\n"
                        } else {
                            out += "    \(call);\n"
                        }
                        out += "}\n\n"
                    }
                }
            }
            out += """
                /* Interface-descriptor accessors — the client binds/creates by &<name>_interface; the server
                 * reads them for globals. Expose each as a plain accessor so Swift gets a clean pointer. */

                """
            for proto in closure {
                for iface in proto.interfaces {
                    out +=
                        "static inline const struct wl_interface *swift_wayland_iface_\(iface.name)(void) { return &\(iface.name)_interface; }\n"
                }
            }

            func callbackFieldName(_ name: String) -> String {
                cxxKeywordIdentifiers.contains(name)
                    ? "swift_wayland_wl_kw_\(name)" : name
            }

            func clientEventParameters(_ event: WMsg) -> [String] {
                var parameters = ["void *", "struct wl_proxy *"]
                for argument in event.args {
                    switch argument.type {
                    case "int", "fd":
                        parameters.append("int32_t")
                    case "uint":
                        parameters.append("uint32_t")
                    case "fixed":
                        parameters.append("wl_fixed_t")
                    case "string":
                        parameters.append("const char *")
                    case "array":
                        parameters.append("struct wl_array *")
                    case "object", "new_id":
                        parameters.append("struct wl_proxy *")
                    default:
                        fatalError(
                            "unsupported event argument type '\(argument.type)' in generated callback"
                        )
                    }
                }
                return parameters
            }

            out += "\n/* Event-listener vtables for the connection owner. */\n"
            for proto in closure {
                for iface in proto.interfaces where !iface.events.isEmpty {
                    out += "struct swift_wayland_\(iface.name)_events {\n"
                    for event in iface.events {
                        let parameters = clientEventParameters(event)
                        out +=
                            "    void (*\(callbackFieldName(event.name)))(\(parameters.joined(separator: ", ")));\n"
                    }
                    out += "};\n"
                    // A core interface's listener comes from the distribution's
                    // libwayland, which may predate the XML: protocols only append
                    // events, so its listener is a prefix of this table. The
                    // registry binds no higher than that libwayland's version, so
                    // the events it lacks are never sent.
                    let relation = proto.name == "wayland" ? ">=" : "=="
                    out +=
                        "_Static_assert(sizeof(struct swift_wayland_\(iface.name)_events) \(relation) sizeof(struct \(iface.name)_listener), \"\(iface.name) listener layout mismatch\");\n"
                }
            }

            out += "\n#endif /* \(guardMacro) */\n"

            try out.write(toFile: "\(outDir)/\(module).h", atomically: true, encoding: .utf8)
            // The module links the libwayland its header is written against, so
            // a package that imports it needs no linker settings of its own.
            try
                "module \(module) {\n    header \"\(module).h\"\n    link \"wayland-\(mode.rawValue)\"\n    export *\n}\n"
                .write(toFile: "\(outDir)/module.modulemap", atomically: true, encoding: .utf8)

        }
        func lowerCamel(_ s: String) -> String {
            let parts = s.split(separator: "_").map(String.init)
            guard let first = parts.first else { return s }
            return first
                + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        }
        func upperCamel(_ s: String) -> String {
            s.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        }
        let swiftKeywords: Set<String> = [
            "import", "class", "enum", "struct", "protocol", "func", "var",
            "let", "return", "in", "default", "operator", "private", "public", "internal", "case",
            "switch",
            "for", "while", "repeat", "if", "else", "guard", "defer", "do", "throw", "throws",
            "try", "as",
            "is", "nil", "true", "false", "self", "init", "deinit", "subscript", "extension",
            "where",
        ]
        func esc(_ s: String) -> String { swiftKeywords.contains(s) ? "`\(s)`" : s }
        func memberName(_ s: String) -> String {
            let candidate = lowerCamel(s)
            guard candidate.first?.isNumber == true else { return esc(candidate) }
            return "_" + candidate
        }
        func enumerationName(_ qualifiedName: String) -> String? {
            enumerationsByName[qualifiedName].map {
                upperCamel($0.interface.name) + upperCamel($0.enumeration.name)
            }
        }
        func resolvedEnumerationName(_ argument: WArg, in interface: Iface) -> String? {
            guard let reference = argument.enumName else { return nil }
            let qualified =
                reference.contains(".")
                ? reference
                : "\(interface.name).\(reference)"
            return enumerationName(qualified)
        }

        func swiftParamType(_ a: WArg, in interface: Iface) -> String {
            if let enumeration = resolvedEnumerationName(a, in: interface) {
                return enumeration
            }
            switch a.type {
            case "int": return "Int32"
            case "fd": return "consuming WaylandOwnedFileDescriptor"
            case "uint": return "UInt32"
            case "fixed": return "Double"
            case "object":
                let interface = a.interface!
                return "WaylandBorrowedObject<\(upperCamel(interface))Server>"
                    + (a.allowNull ? "?" : "")
            case "string":
                return "String" + (a.allowNull ? "?" : "")
            case "array": return "WaylandArrayView"
            case "new_id":
                return "WlNewId<\(upperCamel(a.interface ?? ""))Server>"
            default: return "UInt32"
            }
        }

        func typedEventParamType(_ argument: WArg, in interface: Iface) -> String {
            if let enumeration = resolvedEnumerationName(argument, in: interface) {
                return enumeration
            }
            switch argument.type {
            case "int": return "Int32"
            case "fd": return "Int32"
            case "uint": return "UInt32"
            case "fixed": return "Double"
            case "object", "new_id":
                let referenced = upperCamel(argument.interface ?? "")
                return "WaylandResourceHandle<\(referenced)Server>"
                    + (argument.allowNull ? "?" : "")
            case "string": return "String" + (argument.allowNull ? "?" : "")
            case "array": return "[\(upperCamel(argument.name))Element]"
            default: return "UInt32"
            }
        }

        func wireKind(_ a: WArg) -> String {
            switch a.type {
            case "object", "string": ".\(a.type)(nullable: \(a.allowNull))"
            case "new_id": ".newID"
            case "fd": ".descriptor"
            default: ".\(a.type)"
            }
        }

        func decode(_ a: WArg, _ index: Int, _ iface: Iface) -> String {
            let value = "try frame.\(a.type)(\(index))"
            if let enumeration = resolvedEnumerationName(a, in: iface) {
                let raw = a.type == "int" ? "UInt32(bitPattern: \(value))" : value
                return "\(enumeration)(rawValue: \(raw))"
            }
            let target = upperCamel(a.interface ?? "") + "Server.self"
            switch a.type {
            case "new_id": return "try frame.child(\(index), \(target))"
            case "object":
                return "try frame.\(a.allowNull ? "optionalObject" : "object")(\(index), \(target))"
            case "string" where a.allowNull: return "try frame.optionalString(\(index))"
            default: return value
            }
        }

        func emitTypes(_ protocols: [WaylandProtocol], to path: String, shared: Bool) throws {
            var source = SwiftSourceFileBuilder()
            if !shared { source.addImport("WaylandProtocolTypes") }
            for proto in protocols {
                for interface in proto.interfaces {
                    let interfaceName = upperCamel(interface.name)
                    for (direction, protocolName, messages) in [
                        ("Request", "WaylandRequestOpcode", interface.requests),
                        ("Event", "WaylandEventOpcode", interface.events),
                    ] where !messages.isEmpty {
                        let opcodeName = "\(interfaceName)\(direction)Opcode"
                        let declaration = EnumDeclSyntax(
                            attributes: [
                                .attribute(
                                    AttributeSyntax(
                                        attributeName: IdentifierTypeSyntax(
                                            name: .identifier("frozen"))))
                            ],
                            modifiers: [
                                DeclModifierSyntax(name: .keyword(.package))
                            ],
                            name: .identifier(opcodeName),
                            inheritanceClause: InheritanceClauseSyntax {
                                InheritedTypeSyntax(
                                    type: TypeSyntax(stringLiteral: "UInt16"))
                                InheritedTypeSyntax(
                                    type: TypeSyntax(stringLiteral: protocolName))
                            }
                        ) {
                            for (opcode, message) in messages.enumerated() {
                                DeclSyntax(
                                    """
                                    case \(raw: memberName(message.name)) = \(raw: opcode)
                                    """)
                            }
                        }
                        source.add(DeclSyntax(declaration))
                    }
                    for enumeration in interface.enumerations {
                        let name = interfaceName + upperCamel(enumeration.name)
                        let primaryConformance =
                            enumeration.isBitfield
                            ? "OptionSet"
                            : enumeration.name == "error"
                                ? "WaylandProtocolErrorValue"
                                : "RawRepresentable"
                        let declaration = StructDeclSyntax(
                            attributes: [
                                .attribute(
                                    AttributeSyntax(
                                        attributeName: IdentifierTypeSyntax(
                                            name: .identifier("frozen"))))
                            ],
                            modifiers: [
                                DeclModifierSyntax(name: .keyword(.package))
                            ],
                            name: .identifier(name),
                            inheritanceClause: InheritanceClauseSyntax {
                                InheritedTypeSyntax(
                                    type: TypeSyntax(
                                        stringLiteral: primaryConformance))
                                InheritedTypeSyntax(
                                    type: TypeSyntax(stringLiteral: "Hashable"))
                                InheritedTypeSyntax(
                                    type: TypeSyntax(stringLiteral: "Sendable"))
                            }
                        ) {
                            DeclSyntax("package let rawValue: UInt32")
                            DeclSyntax(
                                """
                                package init(rawValue: UInt32) {
                                    self.rawValue = rawValue
                                }
                                """)
                            for entry in enumeration.entries {
                                let numericValue =
                                    entry.value.hasPrefix("0x")
                                    ? UInt32(entry.value.dropFirst(2), radix: 16)
                                    : UInt32(entry.value)
                                let value =
                                    enumeration.isBitfield && numericValue == 0
                                    ? "[]"
                                    : "Self(rawValue: \(entry.value))"
                                let annotation = value == "[]" ? ": Self" : ""
                                DeclSyntax(
                                    """
                                    package static let \(raw: memberName(entry.name))\(raw: annotation) = \(raw: value)
                                    """)
                            }
                            if !enumeration.isBitfield {
                                let cases = enumeration.entries.map { entry in
                                    "case .\(memberName(entry.name)): \"\(entry.name)\""
                                }.joined(separator: "\n")
                                DeclSyntax(
                                    """
                                    package var knownName: String? {
                                        switch self {
                                        \(raw: cases)
                                        default: nil
                                        }
                                    }
                                    """)
                            }
                        }
                        source.add(DeclSyntax(declaration))
                    }
                }
            }
            try source.write(
                to: path,
                header: [
                    "Generated by SwiftWaylandGen. Do not edit.",
                    "Open protocol values preserve unknown future values and option bits.",
                ])
        }

        if let typesDir {
            try FileManager.default.createDirectory(
                atPath: typesDir, withIntermediateDirectories: true)
            try emitTypes(
                closure.filter { !serverOnly.contains($0.name) },
                to: "\(typesDir)/WaylandProtocolTypes.swift", shared: true)
            if !serverOnly.isEmpty {
                try FileManager.default.createDirectory(
                    atPath: outDir, withIntermediateDirectories: true)
                try emitTypes(
                    closure.filter { serverOnly.contains($0.name) },
                    to: "\(outDir)/ServerProtocolTypes.swift", shared: false)
            }
        }

        if mode == .server {
            let dispatchDir = outDir
            let fm = FileManager.default
            try? fm.createDirectory(atPath: dispatchDir, withIntermediateDirectories: true)

            var emittedFileCount = 0

            func isPureDestructor(_ m: WMsg) -> Bool {
                m.isDestructor && !m.args.contains { $0.type == "new_id" }
            }
            func declaration(_ lines: [String]) -> DeclSyntax {
                DeclSyntax(stringLiteral: lines.joined(separator: "\n"))
            }
            func publicAttribute(_ name: String) -> AttributeListSyntax.Element {
                .attribute(
                    AttributeSyntax(
                        attributeName: IdentifierTypeSyntax(name: .identifier(name))))
            }
            for proto in closure {
                for iface in proto.interfaces {
                    if let only = dispatchOnly, !only.contains(iface.name) { continue }
                    // Core display and registry policy lives in WaylandCore.
                    let isBootstrap =
                        iface.name == "wl_display" || iface.name == "wl_registry"
                    // Untyped new_id (bind-style, no interface) needs the (interface,version,id) triple — not
                    // handled by typed request dispatch. The interface still receives a descriptor.
                    let hasUntypedNewID = iface.requests.contains {
                        $0.args.contains { $0.type == "new_id" && $0.interface == nil }
                    }
                    let dispatchesRequests =
                        !isBootstrap && !hasUntypedNewID && !iface.requests.isEmpty
                    let emitsEvents = !isBootstrap && !iface.events.isEmpty
                    let P = upperCamel(iface.name)
                    var source = SwiftSourceFileBuilder()
                    source.addImport("WaylandWire")
                    source.addImport("WaylandServer", packageAccess: true)
                    let usesProtocolValues =
                        iface.enumerations.contains { $0.name == "error" }
                        || (iface.requests + iface.events).contains {
                            $0.args.contains { $0.enumName != nil }
                        }
                    if usesProtocolValues {
                        source.addImport("WaylandProtocolTypes", packageAccess: true)
                    }
                    // The protocol carries EVERY request, including destructors — a destructor can have
                    // consumer semantics (ext_session_lock_v1.unlock_and_destroy unlocks the session; a
                    // `destroy` may need a protocol-error guard). Pure destructors get a default auto-destroy
                    // impl below, so a consumer that has nothing to add simply doesn't implement them.
                    func methodParams(_ r: WMsg) -> String {
                        // The scoped request gives shared owners the sender's identity and version.
                        (["_ request: WaylandRequest<\(P)Server>"]
                            + r.args.map { "\(esc($0.name)): \(swiftParamType($0, in: iface))" })
                            .joined(separator: ", ")
                    }
                    if dispatchesRequests {
                        let requestMembers = iface.requests.map { request in
                            declaration([
                                "func \(esc(lowerCamel(request.name)))(\(methodParams(request)))"
                            ])
                        }
                        let requests = ProtocolDeclSyntax(
                            attributes: [publicAttribute("MainActor")],
                            modifiers: [DeclModifierSyntax(name: .keyword(.package))],
                            name: .identifier("\(P)Requests"),
                            inheritanceClause: InheritanceClauseSyntax {
                                InheritedTypeSyntax(
                                    type: TypeSyntax(stringLiteral: "AnyObject"))
                            }
                        ) {
                            for member in requestMembers {
                                member
                            }
                        }
                        source.add(DeclSyntax(requests))
                    }
                    // Default auto-destroy for the pure destructors (destructor requests with no new_id): the
                    // trampoline routes through the handler so an override wins, but the common case needs no code.
                    let pureDtors = iface.requests.filter { isPureDestructor($0) }
                    if dispatchesRequests && !pureDtors.isEmpty {
                        let members = pureDtors.map { request in
                            declaration([
                                "func \(esc(lowerCamel(request.name)))(\(methodParams(request))) {",
                                "    request.destroy()",
                                "}",
                            ])
                        }
                        let defaults = try ExtensionDeclSyntax(
                            "package extension \(raw: P)Requests"
                        ) {
                            for member in members {
                                member
                            }
                        }
                        source.add(DeclSyntax(defaults))
                    }

                    var serverMembers: [DeclSyntax] = [
                        declaration([
                            "package typealias Requests = \(dispatchesRequests ? "any \(P)Requests" : "AnyObject")"
                        ]),
                        declaration(["package static let protocolVersion: Int32 = \(iface.version)"]
                        ),
                        declaration(["package static let maximumVersion = protocolVersion"]),
                        declaration([
                            "package static let descriptor = WaylandServerInterfaceDescriptor(\"\(iface.name)\")"
                        ]),
                    ]
                    if dispatchesRequests {
                        var lines = [
                            "@MainActor package static func methods(_ handler: Requests?) -> WaylandMethods? {",
                            "WaylandMethods(\(P)Server.self, signature: { opcode, version in",
                            "switch opcode {",
                        ]
                        for (op, request) in iface.requests.enumerated() {
                            let kinds = request.args.map(wireKind).joined(separator: ", ")
                            lines.append("case \(op) where version >= \(request.since): [\(kinds)]")
                        }
                        lines += [
                            "default: nil", "}", "}, invoke: { frame in",
                            "let target = frame.request()", "switch frame.opcode {",
                        ]
                        for (op, r) in iface.requests.enumerated() {
                            lines.append("case \(op):")
                            if isPureDestructor(r) {
                                lines.append("guard let handler else { target.destroy(); return }")
                            } else {
                                lines.append(
                                    "guard let handler else { throw WireFailure.unknownOpcode }")
                            }
                            let args = r.args.enumerated().map { index, a in
                                "\(esc(a.name)): \(decode(a, index, iface))"
                            }
                            let all = (["target"] + args).joined(separator: ", ")
                            lines.append("handler.\(esc(lowerCamel(r.name)))(\(all))")
                            if r.isDestructor && !isPureDestructor(r) {
                                lines.append("target.destroy()")
                            }
                        }
                        lines += ["default: throw WireFailure.unknownOpcode", "}", "})", "}"]
                        serverMembers.append(declaration(lines))
                    }

                    let server = EnumDeclSyntax(
                        modifiers: [DeclModifierSyntax(name: .keyword(.package))],
                        name: .identifier("\(P)Server"),
                        inheritanceClause: InheritanceClauseSyntax {
                            InheritedTypeSyntax(
                                type: TypeSyntax(
                                    stringLiteral: "WaylandServerInterface"))
                        }
                    ) {
                        for member in serverMembers {
                            member
                        }
                    }
                    source.add(DeclSyntax(server))

                    if emitsEvents {
                        var eventMembers: [DeclSyntax] = []
                        for event in iface.events where event.since > 1 {
                            let capability = "supports" + upperCamel(event.name)
                            eventMembers.append(
                                declaration([
                                    "var \(capability): Bool {",
                                    "    guard let version else { return false }",
                                    "    return version >= \(event.since)",
                                    "}",
                                ]))
                        }
                        for (opcode, event) in iface.events.enumerated() {
                            let arrayArguments = event.args.filter { $0.type == "array" }
                            let genericParameters =
                                arrayArguments.isEmpty
                                ? ""
                                : "<"
                                    + arrayArguments.map {
                                        upperCamel($0.name) + "Element: BitwiseCopyable"
                                    }.joined(separator: ", ") + ">"
                            let parameters = event.args.map {
                                "\(esc($0.name)): \(typedEventParamType($0, in: iface))"
                            }.joined(separator: ", ")
                            let parameterClause = parameters.isEmpty ? "" : parameters
                            var lines = [
                                "@discardableResult",
                                "func send\(upperCamel(event.name))\(genericParameters)(\(parameterClause)) -> Bool {",
                                "guard let _version = self.version, _version >= \(event.since) else { return false }",
                            ]
                            var rights: [String] = []
                            var values: [String] = []
                            for a in event.args {
                                let name = esc(a.name)
                                switch a.type {
                                case "object", "new_id":
                                    let local = "_id\(values.count)"
                                    if a.allowNull {
                                        lines.append(
                                            "if let object = \(name), object.clientID != self.clientID || !object.isLive { return false }"
                                        )
                                        values.append(".object(\(name)?.objectID)")
                                    } else {
                                        lines.append(
                                            "guard \(name).clientID == self.clientID, let \(local) = \(name).objectID else { return false }"
                                        )
                                        values.append(
                                            a.type == "new_id"
                                                ? ".newID(\(local))" : ".object(\(local))")
                                    }
                                case "array": values.append(".array(waylandArrayBytes(\(name)))")
                                case "fixed": values.append(".fixed(waylandFixed(\(name)))")
                                case "fd":
                                    values.append(".descriptor(\(rights.count))")
                                    rights.append(name)
                                case "int" where a.enumName != nil:
                                    values.append(".int(Int32(bitPattern: \(name).rawValue))")
                                case "uint" where a.enumName != nil:
                                    values.append(".uint(\(name).rawValue)")
                                default: values.append(".\(a.type)(\(name))")
                                }
                            }
                            let signature = event.args.map(wireKind).joined(separator: ", ")
                            lines.append(
                                "return self._send(\(opcode), signature: [\(signature)], values: [\(values.joined(separator: ", "))], descriptors: [\(rights.joined(separator: ", "))])"
                            )
                            lines.append("}")
                            eventMembers.append(declaration(lines))

                            let createdArguments = event.args.filter {
                                $0.type == "new_id"
                                    && $0.interface != nil
                            }
                            if createdArguments.count == 1,
                                event.args.count == 1,
                                let createdInterfaceName =
                                    createdArguments[0].interface,
                                let createdInterface = closure
                                    .lazy
                                    .flatMap(\.interfaces)
                                    .first(where: {
                                        $0.name == createdInterfaceName
                                    })
                            {
                                let child = upperCamel(createdInterfaceName)
                                let childDispatchesRequests =
                                    createdInterface.name != "wl_display"
                                    && createdInterface.name != "wl_registry"
                                    && !createdInterface.requests.contains {
                                        $0.args.contains {
                                            $0.type == "new_id" && $0.interface == nil
                                        }
                                    }
                                    && !createdInterface.requests.isEmpty
                                let childRequiresPolicyOwner =
                                    childDispatchesRequests
                                    && createdInterface.requests.contains {
                                        !isPureDestructor($0)
                                    }
                                let childOwnerConstraint =
                                    childRequiresPolicyOwner
                                    ? "\(child)Requests"
                                    : "AnyObject"
                                let childHandler =
                                    childDispatchesRequests
                                    ? (childRequiresPolicyOwner
                                        ? "{ $0 }"
                                        : "{ $0 as? any \(child)Requests }")
                                    : "{ $0 }"
                                let argumentName =
                                    esc(createdArguments[0].name)
                                eventMembers.append(
                                    declaration([
                                        "@discardableResult",
                                        "func create\(upperCamel(event.name))<Owner: \(childOwnerConstraint)>(",
                                        "    owner: (WaylandResourceHandle<\(child)Server>) -> Owner?,",
                                        "    installed: (Owner) -> Void = { _ in }",
                                        ") -> Owner? {",
                                        "    WaylandResource.createChild(",
                                        "        parent: self,",
                                        "        interface: \(child)Server.self,",
                                        "        version: Swift.min(",
                                        "            version ?? 1,",
                                        "            \(child)Server.maximumVersion),",
                                        "        owner: owner,",
                                        "        handler: \(childHandler),",
                                        "        installed: installed,",
                                        "        publish: {",
                                        "            send\(upperCamel(event.name))(\(argumentName): $0)",
                                        "        })",
                                        "}",
                                    ]))
                            }
                        }
                        let events = try ExtensionDeclSyntax(
                            "package extension WaylandResourceHandle where Interface == \(raw: P)Server"
                        ) {
                            for member in eventMembers {
                                member
                            }
                        }
                        source.add(DeclSyntax(events))
                    }

                    if let errorEnumeration = iface.enumerations.first(where: { $0.name == "error" }
                    ) {
                        let errorType = upperCamel(iface.name) + upperCamel(errorEnumeration.name)
                        let errors = try ExtensionDeclSyntax(
                            "package extension WaylandRequest where Interface == \(raw: P)Server"
                        ) {
                            declaration([
                                "func postError(_ code: \(errorType), message: String) {",
                                "    postError(code: code.rawValue, message: message)",
                                "}",
                            ])
                        }
                        source.add(DeclSyntax(errors))

                        let handleErrors = try ExtensionDeclSyntax(
                            "package extension WaylandResourceHandle where Interface == \(raw: P)Server"
                        ) {
                            declaration([
                                "@discardableResult",
                                "func postError(_ code: \(errorType), message: String) -> Bool {",
                                "    postError(code: code.rawValue, message: message)",
                                "}",
                            ])
                        }
                        source.add(DeclSyntax(handleErrors))
                    }

                    // Each child descriptor owns its creation API. Request-bearing resources require
                    // their owner to implement the generated request protocol. Destroy-only resources
                    // deliberately accept any owner so the generated fallback destroy path remains valid.
                    let requiresPolicyOwner =
                        dispatchesRequests
                        && iface.requests.contains { !isPureDestructor($0) }
                    let ownerConstraint =
                        requiresPolicyOwner
                        ? "\(P)Requests"
                        : "AnyObject"
                    let handlerBinding =
                        dispatchesRequests
                        ? (requiresPolicyOwner
                            ? "{ $0 }"
                            : "{ $0 as? any \(P)Requests }")
                        : "{ $0 }"
                    var newIDMembers = [
                        declaration([
                            "@discardableResult",
                            "@MainActor",
                            "func create<Owner: \(ownerConstraint)>(",
                            "    owner: (WaylandResourceHandle<\(P)Server>) -> Owner?,",
                            "    installed: (Owner) -> Void = { _ in }",
                            ") -> Owner? {",
                            "    _create(owner: owner, handler: \(handlerBinding), installed: installed)",
                            "}",
                        ])
                    ]
                    if iface.name == "wl_callback"
                        || iface.name == "wp_presentation_feedback"
                    {
                        newIDMembers.append(
                            declaration([
                                "@discardableResult",
                                "@MainActor",
                                "func createBare() -> WaylandResourceReference<\(P)Server>? {",
                                "    _createBare()",
                                "}",
                            ]))
                    }
                    let newID = try ExtensionDeclSyntax(
                        "package extension WlNewId where Interface == \(raw: P)Server"
                    ) {
                        for member in newIDMembers {
                            member
                        }
                    }
                    source.add(DeclSyntax(newID))

                    let serverFactories = try ExtensionDeclSyntax(
                        "package extension \(raw: P)Server"
                    ) {
                        declaration([
                            "@MainActor",
                            "static func global<Implementation: AnyObject & \(ownerConstraint)>(",
                            "    implementation: Implementation,",
                            "    advertisedVersion: Int32 = maximumVersion,",
                            "    installed: @escaping (Implementation, WaylandResourceHandle<\(P)Server>) -> Void = { _, _ in }",
                            ") -> WaylandGlobalSpecification<\(P)Server> {",
                            "    WaylandGlobalSpecification(",
                            "        implementation: implementation,",
                            "        advertisedVersion: advertisedVersion,",
                            "        owner: { implementation, _ in implementation },",
                            "        handler: \(handlerBinding),",
                            "        installed: { implementation, _, handle in",
                            "            installed(implementation, handle)",
                            "        })",
                            "}",
                        ])
                        declaration([
                            "@MainActor",
                            "static func global<Implementation: AnyObject, Owner: \(ownerConstraint)>(",
                            "    implementation: Implementation,",
                            "    advertisedVersion: Int32 = maximumVersion,",
                            "    owner: @escaping (Implementation, WaylandResourceHandle<\(P)Server>) -> Owner?,",
                            "    installed: @escaping (Implementation, Owner, WaylandResourceHandle<\(P)Server>) -> Void = { _, _, _ in }",
                            ") -> WaylandGlobalSpecification<\(P)Server> {",
                            "    WaylandGlobalSpecification(",
                            "        implementation: implementation,",
                            "        advertisedVersion: advertisedVersion,",
                            "        owner: owner, handler: \(handlerBinding),",
                            "        installed: installed)",
                            "}",
                        ])
                    }
                    source.add(DeclSyntax(serverFactories))
                    try source.write(
                        to: "\(dispatchDir)/\(P).swift",
                        header: [
                            "Generated by SwiftWaylandGen. Do not edit.",
                            "Typed server descriptor and dispatch for \(iface.name).",
                        ])
                    emittedFileCount += 1
                }
            }

            FileHandle.standardError.write(
                "emitted dispatch for \(emittedFileCount) interface(s)\n"
                    .data(using: .utf8)!)
        }

        // ── Typed Swift event dispatch (client mode, opt-in via --dispatch) ─────────────────
        // The mirror of the server layer: for each interface with events, a handler protocol (one method
        // per event), the libwayland `<iface>_listener` filled with @convention(c) trampolines, retained
        // owner recovery from proxy-scoped userdata, and an installListener(_:) operation on the owned
        // proxy. Requests are sent through libwayland's own `<iface>_<request>` proxy inlines until the
        // generated request surface lands. Ordinary object event arguments remain borrowed; event new_id
        // arguments transfer an owned proxy carrying the parent's connection lifetime.
        func clientEventSwiftType(_ a: WArg, in interface: Iface) -> String {
            if let enumeration = resolvedEnumerationName(a, in: interface) {
                return enumeration
            }
            switch a.type {
            case "int": return "Int32"
            case "fd": return "consuming WaylandClientOwnedFileDescriptor"
            case "uint": return "UInt32"
            case "fixed": return "Double"
            case "string": return "String" + (a.allowNull ? "?" : "")
            case "array": return "WaylandClientArrayView" + (a.allowNull ? "?" : "")
            case "object":
                return "WaylandBorrowedProxy<\(upperCamel(a.interface ?? ""))Client>"
                    + (a.allowNull ? "?" : "")
            case "new_id":
                return "WaylandProxy<\(upperCamel(a.interface ?? ""))Client>"
                    + (a.allowNull ? "?" : "")
            default: return "UInt32"
            }
        }
        func clientEventCType(_ a: WArg) -> String {
            switch a.type {
            case "int", "fd": return "Int32"
            case "uint": return "UInt32"
            case "fixed": return "wl_fixed_t"
            case "string": return "UnsafePointer<CChar>?"
            case "array": return "UnsafeMutablePointer<wl_array>?"
            case "object", "new_id": return "OpaquePointer?"
            default: return "UInt32"
            }
        }

        func clientRequestSwiftType(_ argument: WArg, in interface: Iface) -> String {
            if let enumeration = resolvedEnumerationName(argument, in: interface) {
                return enumeration
            }
            switch argument.type {
            case "int": return "Int32"
            case "uint": return "UInt32"
            case "fixed": return "Double"
            case "string": return "String" + (argument.allowNull ? "?" : "")
            case "array":
                return "WaylandClientArrayArgument"
                    + (argument.allowNull ? "?" : "")
            case "object":
                return "WaylandProxy<\(upperCamel(argument.interface ?? ""))Client>"
                    + (argument.allowNull ? "?" : "")
            case "fd": return "consuming WaylandClientOwnedFileDescriptor"
            default: return "UInt32"
            }
        }

        func clientRequestCFunction(
            interface: Iface,
            request: WMsg
        ) -> String {
            "swift_wayland_client_request_\(interface.name)_\(request.name)"
        }

        func clientRequestCArgument(
            _ argument: WArg,
            in interface: Iface
        ) -> String {
            let name = esc(argument.name)
            if resolvedEnumerationName(argument, in: interface) != nil {
                return argument.type == "int"
                    ? "Int32(bitPattern: \(name).rawValue)"
                    : "\(name).rawValue"
            }
            switch argument.type {
            case "fixed":
                return "swift_wayland_fixed_from_double(\(name))"
            case "string":
                return "_\(name)CString"
            case "array":
                return "_\(name)Array"
            case "object":
                return "_\(name)Proxy"
            case "fd":
                return "_\(name)Descriptor"
            default:
                return name
            }
        }

        func clientRequestScopedLines(
            scopes: ArraySlice<WArg>,
            base: [String],
            resultType: String,
            indent: String = ""
        ) -> [String] {
            guard let argument = scopes.first else {
                return base.map { indent + $0 }
            }
            let remaining = scopes.dropFirst()
            let name = esc(argument.name)
            let innerIndent = indent + "    "
            let nested = clientRequestScopedLines(
                scopes: remaining,
                base: base,
                resultType: resultType,
                indent: innerIndent)
            switch argument.type {
            case "string" where argument.allowNull:
                return [
                    "\(indent)if let \(name) {",
                    "\(innerIndent)return try \(name).withCString { (_\(name)CString: UnsafePointer<CChar>) throws(WaylandProxyError) -> \(resultType) in",
                ]
                    + clientRequestScopedLines(
                        scopes: remaining,
                        base: base,
                        resultType: resultType,
                        indent: innerIndent + "    ")
                    + [
                        "\(innerIndent)}",
                        "\(indent)}",
                        "\(indent)let _\(name)CString: UnsafePointer<CChar>? = nil",
                    ]
                    + clientRequestScopedLines(
                        scopes: remaining,
                        base: base,
                        resultType: resultType,
                        indent: indent)
            case "string":
                return [
                    "\(indent)return try \(name).withCString { (_\(name)CString: UnsafePointer<CChar>) throws(WaylandProxyError) -> \(resultType) in"
                ] + nested + [
                    "\(indent)}"
                ]
            case "array" where argument.allowNull:
                return [
                    "\(indent)if let \(name) {",
                    "\(innerIndent)return try unsafe \(name).withNativeArray { (_\(name)Array: UnsafeMutablePointer<wl_array>) throws(WaylandProxyError) -> \(resultType) in",
                ]
                    + clientRequestScopedLines(
                        scopes: remaining,
                        base: base,
                        resultType: resultType,
                        indent: innerIndent + "    ")
                    + [
                        "\(innerIndent)}",
                        "\(indent)}",
                        "\(indent)let _\(name)Array: UnsafeMutablePointer<wl_array>? = nil",
                    ]
                    + clientRequestScopedLines(
                        scopes: remaining,
                        base: base,
                        resultType: resultType,
                        indent: indent)
            case "array":
                return [
                    "\(indent)return try unsafe \(name).withNativeArray { (_\(name)Array: UnsafeMutablePointer<wl_array>) throws(WaylandProxyError) -> \(resultType) in"
                ] + nested + [
                    "\(indent)}"
                ]
            default:
                return clientRequestScopedLines(
                    scopes: remaining,
                    base: base,
                    resultType: resultType,
                    indent: indent)
            }
        }

        func charge(_ arguments: [WArg], prefix: String = "") -> String {
            let costs = arguments.filter { ["string", "array"].contains($0.type) }.map { argument in
                let name = prefix.isEmpty ? esc(argument.name) : prefix + argument.name
                let count = argument.type == "string" ? "utf8.count" : "byteCount"
                return argument.allowNull ? "(\(name)?.\(count) ?? 0)" : "\(name).\(count)"
            }
            let bytes = costs.isEmpty ? "0" : costs.joined(separator: " + ")
            return "bytes: \(bytes), rights: \(arguments.filter { $0.type == "fd" }.count)"
        }

        func clientRequestDeclaration(
            _ request: WMsg,
            in interface: Iface
        ) -> [String] {
            if interface.name == "wl_surface", request.name == "commit" {
                // Surface admission supplies the only commit entry point.
                return [
                    "internal func encodeCommit() throws(WaylandProxyError) {",
                    "    let key = try checkedID(in: session)",
                    "    try session.send { (native: NativeClient) throws(WaylandProxyError) in",
                    "        unsafe swift_wayland_client_request_wl_surface_commit(try native.proxy(key))",
                    "    }",
                    "}",
                ]
            }
            if interface.name == "wl_registry", request.name == "bind" {
                return [
                    "func bind<Bound: WaylandClientInterface>(",
                    "    name: UInt32,",
                    "    version: UInt32,",
                    "    as _: Bound.Type",
                    ") throws(WaylandProxyError) -> WaylandProxy<Bound> {",
                    "    guard version <= Bound.maximumVersion else {",
                    "        throw .unsupportedVersion(",
                    "            required: version,",
                    "            actual: Bound.maximumVersion)",
                    "    }",
                    "    let key = try checkedID(in: session)",
                    "    let route = ClientRoute(version: version)",
                    "    try session.send { (native: NativeClient) throws(WaylandProxyError) in",
                    "        try native.bind(key, name, route, Bound.self)",
                    "    }",
                    "    return WaylandProxy<Bound>(session: session, route: route, retaining: [self])",
                    "}",
                ]
            }

            let arguments = request.args.filter { $0.type != "new_id" }
            let registry = interface.name == "wl_display" && request.name == "get_registry"
            let parameters =
                registry
                ? "subscriptions: [String: ClientSubscription]? = nil"
                : arguments.map {
                    "\(esc($0.name)): \(clientRequestSwiftType($0, in: interface))"
                }.joined(separator: ", ")
            let createdArgument = request.args.first { $0.type == "new_id" }
            let returnType =
                createdArgument.map {
                    " -> WaylandProxy<\(upperCamel($0.interface ?? ""))Client>"
                } ?? ""
            var lines = [
                "func \(esc(lowerCamel(request.name)))(\(parameters)) throws(WaylandProxyError)\(returnType) {"
            ]
            if request.since > 1 {
                lines += [
                    "    guard version >= \(request.since) else {",
                    "        throw .unsupportedVersion(",
                    "            required: \(request.since), actual: version)",
                    "    }",
                ]
            }
            lines.append("    let _key = try checkedID(in: session)")
            if interface.name == "wl_surface", !request.isDestructor {
                lines.append(
                    "    guard session.encoding?.surface == _key else { throw .staleSurface }")
            }
            if !request.isDestructor,
                [
                    "wp_linux_drm_syncobj_surface_v1", "wp_commit_timer_v1", "wp_viewport",
                    "wp_alpha_modifier_surface_v1", "wp_color_management_surface_v1",
                ].contains(interface.name)
                    || (interface.name == "xdg_surface" && request.name == "set_window_geometry")
                    || request.name == "ack_configure"
            {
                lines.append("    try requireSurfaceBatch()")
            }
            var body = ["        let _proxy = try unsafe native.proxy(_key)"]
            for argument in arguments where argument.type == "object" {
                let name = esc(argument.name)
                lines.append(
                    "    let _\(name)Key = try \(name)\(argument.allowNull ? "?" : "").checkedID(in: session)"
                )
                body.append("        let _\(name)Proxy = try unsafe native.proxy(_\(name)Key)")
            }
            if interface.name == "wp_presentation", request.name == "feedback" {
                lines.append(
                    "    guard session.encoding?.surface == _surfaceKey else { throw .staleSurface }"
                )
            }
            for argument in arguments where argument.type == "fd" {
                let name = esc(argument.name)
                lines.append("    let _\(name)Right = ClientRight(\(name).take())")
                body += [
                    "        let _\(name)Descriptor = _\(name)Right.take()",
                    "        defer { WaylandClientOwnedFileDescriptor.closeTransferred(_\(name)Descriptor) }",
                ]
            }
            var result: [String] = []
            let callArguments =
                (["_proxy"]
                + arguments.map {
                    clientRequestCArgument($0, in: interface)
                }).joined(separator: ", ")
            let function = clientRequestCFunction(
                interface: interface,
                request: request)
            let base: [String]
            if let createdArgument {
                let child = upperCamel(createdArgument.interface ?? "")
                // The created object retains the objects its request named,
                // as it retains the proxy that created it.
                let retained = arguments.filter { $0.type == "object" }.map { esc($0.name) }
                base = [
                    "guard let _created = unsafe \(function)(\(callArguments)) else {",
                    "    throw WaylandProxyError.proxyCreationFailed",
                    "}",
                    "try unsafe native.adopt(_created, _route, \(child)Client.self\(registry ? ", subscriptions: subscriptions" : ""))",
                ]
                lines.append("    let _route = ClientRoute(version: self.version)")
                result = [
                    "    return WaylandProxy<\(child)Client>(session: session, route: _route, retaining: [self] + ([\(retained.joined(separator: ", "))] as [AnyObject?]).compactMap { $0 })"
                ]
                if retained.isEmpty {
                    result = [
                        "    return WaylandProxy<\(child)Client>(session: session, route: _route, retaining: [self])"
                    ]
                }
            } else {
                base = [
                    "unsafe \(function)(\(callArguments))",
                    "return",
                ]
            }
            let scopes = arguments.filter {
                ["string", "array"].contains($0.type)
            }
            lines.append(
                "    try session.send(\(charge(arguments))) { (native: NativeClient) throws(WaylandProxyError) in"
            )
            lines += body
            if request.isDestructor {
                lines.append("        defer { native.forget(_key) }")
                result.insert("    invalidate()", at: 0)
            }
            lines += clientRequestScopedLines(
                scopes: scopes[...], base: base, resultType: "Void", indent: "        ")
            lines += ["    }"] + result + ["}"]
            return lines
        }

        if mode == .client, let dispatchDir {
            let fm = FileManager.default
            try? fm.createDirectory(atPath: dispatchDir, withIntermediateDirectories: true)
            var emittedFileCount = 0

            func clientDeclaration(_ lines: [String]) -> DeclSyntax {
                DeclSyntax(stringLiteral: lines.joined(separator: "\n"))
            }

            for proto in closure {
                for iface in proto.interfaces {
                    if let only = dispatchOnly, !only.contains(iface.name) { continue }
                    // wl_display's events (error/delete_id) are handled by libwayland's own dispatcher; a
                    // client never adds a listener to it. wl_registry IS listened to, so it stays.
                    let P = upperCamel(iface.name)
                    var source = SwiftSourceFileBuilder()
                    source.linuxOnly = true
                    source.addImport(
                        "WaylandClientC",
                        packageAccess: false)
                    if (iface.requests + iface.events).flatMap(\.args).contains(where: {
                        resolvedEnumerationName($0, in: iface) != nil
                    }) {
                        source.addImport("WaylandProtocolTypes", packageAccess: true)
                    }

                    let descriptor = EnumDeclSyntax(
                        modifiers: [DeclModifierSyntax(name: .keyword(.package))],
                        name: .identifier("\(P)Client"),
                        inheritanceClause: InheritanceClauseSyntax {
                            InheritedTypeSyntax(
                                type: TypeSyntax(
                                    stringLiteral: "WaylandClientInterface"))
                        }
                    ) {
                        clientDeclaration([
                            "package nonisolated static let descriptor = unsafe WaylandClientInterfaceDescriptor(",
                            "    nativeInterface: swift_wayland_iface_\(iface.name)())",
                        ])
                        // The loaded libwayland decodes a core interface's
                        // events with its own `wl_interface`, so a bind above
                        // that interface's version would admit events it
                        // cannot decode. An extension's interface is this
                        // package's own, at the XML's version.
                        clientDeclaration([
                            "package nonisolated static let protocolVersion: UInt32 = \(iface.version)"
                        ])
                        clientDeclaration([
                            "package nonisolated static let maximumVersion: UInt32 = unsafe min(",
                            "    protocolVersion, UInt32(descriptor.nativeInterface.pointee.version))",
                        ])
                        // Releasing a proxy sends its destructor only when the
                        // interface has exactly one and it takes no argument:
                        // with a choice, as `ext_session_lock_v1` offers
                        // between `destroy` and `unlock_and_destroy`, the
                        // owner must choose.
                        let destructors = iface.requests.filter(\.isDestructor)
                        if destructors.count == 1, let destructor = destructors.first,
                            destructor.args.isEmpty
                        {
                            clientDeclaration([
                                "package nonisolated static let releaseDestructorSince: UInt32? = \(destructor.since)"
                            ])
                            clientDeclaration([
                                "@unsafe package nonisolated static func sendReleaseDestructor(_ proxy: OpaquePointer) {",
                                "    unsafe \(clientRequestCFunction(interface: iface, request: destructor))(proxy)",
                                "}",
                            ])
                        } else {
                            clientDeclaration([
                                "package nonisolated static let releaseDestructorSince: UInt32? = nil"
                            ])
                            clientDeclaration([
                                "@unsafe package nonisolated static func sendReleaseDestructor(_ proxy: OpaquePointer) {",
                                "    unsafe wl_proxy_destroy(proxy)",
                                "}",
                            ])
                        }
                    }
                    source.add(DeclSyntax(descriptor))

                    if !iface.requests.isEmpty {
                        let requestMembers = iface.requests.filter {
                            iface.name != "xdg_wm_base" || $0.name != "pong"
                        }.map {
                            clientDeclaration(
                                clientRequestDeclaration($0, in: iface))
                        }
                        let requests = try ExtensionDeclSyntax(
                            "package extension WaylandProxy where Interface == \(raw: P)Client"
                        ) {
                            for member in requestMembers {
                                member
                            }
                        }
                        source.add(DeclSyntax(requests))
                        // Only these requests can originate on the renderer.
                        // Both encoders use the same XML argument and lifetime rules.
                        let renderRequests: [String: Set<String>] = [
                            "wl_surface": [
                                "frame", "commit", "attach", "damage_buffer", "set_opaque_region",
                            ],
                            "wl_compositor": ["create_region"],
                            "wl_region": ["add", "destroy"],
                            "wp_presentation": ["feedback"],
                            "wp_commit_timer_v1": ["set_timestamp"],
                            "wp_color_management_surface_v1": ["set_image_description"],
                            "zwp_linux_dmabuf_v1": ["create_params"],
                            "zwp_linux_buffer_params_v1": ["add", "create_immed", "destroy"],
                            "wp_linux_drm_syncobj_manager_v1": ["import_timeline"],
                            "wp_linux_drm_syncobj_surface_v1": [
                                "set_acquire_point", "set_release_point",
                            ],
                        ]
                        if let names = renderRequests[iface.name] {
                            let members = iface.requests.filter { names.contains($0.name) }.map {
                                clientDeclaration(
                                    clientRequestDeclaration($0, in: iface).map {
                                        $0.replacingOccurrences(
                                            of: "WaylandProxy<", with: "WaylandRenderProxy<"
                                        )
                                        .replacingOccurrences(
                                            of: "ClientRoute(version: self.version)",
                                            with:
                                                "ClientRoute(version: self.version, render: session.receive)"
                                        )
                                    })
                            }
                            let render = try ExtensionDeclSyntax(
                                "package extension WaylandRenderProxy where Interface == \(raw: P)Client"
                            ) {
                                for member in members { member }
                            }
                            source.add(DeclSyntax(render))
                        }
                    }

                    if iface.events.isEmpty || iface.name == "wl_display" {
                        try source.write(
                            to: "\(dispatchDir)/\(P).swift",
                            header: [
                                "Generated by SwiftWaylandGen. Do not edit.",
                                "Typed client descriptor and event dispatch for \(iface.name).",
                            ])
                        emittedFileCount += 1
                        continue
                    }
                    let eventMembers = iface.events.map { event in
                        let params =
                            (["_ proxy: WaylandBorrowedProxy<\(P)Client>"]
                            + event.args.map {
                                "\(esc($0.name)): \(clientEventSwiftType($0, in: iface))"
                            }).joined(separator: ", ")
                        return "    func \(esc(lowerCamel(event.name)))(\(params))"
                    }
                    if iface.name != "xdg_wm_base" {
                        source.add(
                            clientDeclaration(
                                [
                                    "@MainActor",
                                    "package protocol \(P)Events: AnyObject {",
                                ] + eventMembers + ["}"]))
                    }

                    var listenerLines = [
                        "nonisolated(unsafe) private static let listener: UnsafeMutablePointer<swift_wayland_\(iface.name)_events> = {",
                        "    let p = UnsafeMutablePointer<swift_wayland_\(iface.name)_events>.allocate(capacity: 1)",
                        "    unsafe p.initialize(to: swift_wayland_\(iface.name)_events())",
                    ]
                    for e in iface.events {
                        let field =
                            cxxKeywordIdentifiers.contains(e.name)
                            ? "swift_wayland_wl_kw_\(e.name)" : e.name
                        listenerLines.append(
                            "    unsafe p.pointee.\(field) = \(esc(lowerCamel(e.name) + "_impl"))")
                    }
                    listenerLines.append(contentsOf: [
                        "    return unsafe p",
                        "}()",
                    ])
                    var clientMembers: [DeclSyntax] = [
                        clientDeclaration(listenerLines),
                        clientDeclaration([
                            "@unsafe static func listen(_ proxy: OpaquePointer, _ data: UnsafeMutableRawPointer) -> Int32 {",
                            "    unsafe swift_wayland_client_install_listener(proxy, listener, data)",
                            "}",
                        ]),
                    ]

                    for e in iface.events {
                        let vname = esc(lowerCamel(e.name) + "_impl")
                        let cparams =
                            (["UnsafeMutableRawPointer?", "OpaquePointer?"]
                            + e.args.map { clientEventCType($0) }).joined(separator: ", ")
                        let cp = (["data", "proxy"] + e.args.map { esc($0.name) }).joined(
                            separator: ", ")
                        // Events transfer ownership even when the weak receiver has gone away.
                        var descriptors: [String] = []
                        var children: [String] = []
                        let call = e.args.map { argument in
                            let label = esc(argument.name)
                            let name = label
                            let value: String
                            if let enumeration = resolvedEnumerationName(
                                argument, in: iface)
                            {
                                value =
                                    argument.type == "int"
                                    ? "\(enumeration)(rawValue: UInt32(bitPattern: \(name)))"
                                    : "\(enumeration)(rawValue: \(name))"
                            } else {
                                switch argument.type {
                                case "fixed":
                                    value = "swift_wayland_fixed_to_double(\(name))"
                                case "string":
                                    value =
                                        argument.allowNull
                                        ? "unsafe \(name).map { unsafe String(cString: $0) }"
                                        : "unsafe String(cString: \(name)!)"
                                case "array":
                                    value =
                                        argument.allowNull
                                        ? "\(name) == nil ? nil : .some(WaylandClientArrayView(\(name)!))"
                                        : "unsafe WaylandClientArrayView(\(name)!)"
                                case "object":
                                    let type = upperCamel(argument.interface ?? "")
                                    if argument.allowNull {
                                        value =
                                            "unsafe _context.native.route(\(name)).map { WaylandBorrowedProxy<\(type)Client>($0) }"
                                    } else {
                                        descriptors.append(
                                            "    guard let _object_\(argument.name) = unsafe _context.native.route(\(name)) else { return }"
                                        )
                                        value =
                                            "WaylandBorrowedProxy<\(type)Client>(_object_\(argument.name))"
                                    }
                                case "new_id":
                                    let type = upperCamel(argument.interface ?? "")
                                    descriptors.append(
                                        "    guard let _route_\(argument.name) = unsafe _context.native.child(\(name)!, \(type)Client.self) else { return }"
                                    )
                                    children.append(
                                        "        let _v_\(argument.name) = WaylandProxy<\(type)Client>(session: session, route: _route_\(argument.name))"
                                    )
                                    return "\(label): _v_\(argument.name)"
                                case "fd":
                                    descriptors.insert(
                                        "    let _right_\(argument.name) = ClientRight(\(name))",
                                        at: 0)
                                    return
                                        "\(label): WaylandClientOwnedFileDescriptor(_right_\(argument.name).take())"
                                default:
                                    value = name
                                }
                            }
                            descriptors.append(
                                "    let _v_\(argument.name): \(clientEventSwiftType(argument, in: iface)) = \(value)"
                            )
                            return "\(label): _v_\(argument.name)"
                        }
                        let args = (["WaylandBorrowedProxy<\(P)Client>(target)"] + call).joined(
                            separator: ", ")
                        var callback = [
                            "private static let \(vname): @Sendable @convention(c) (\(cparams)) -> Void = { \(cp) in",
                            "    let _context = unsafe WaylandClientListenerContext.recover(data!)",
                        ]
                        if iface.name == "xdg_wm_base", e.name == "ping" {
                            callback += [
                                "    _context.native.checkOwner()",
                                "    unsafe swift_wayland_client_request_xdg_wm_base_pong(proxy!, serial)",
                            ]
                        } else {
                            if iface.name == "wl_registry" {
                                descriptors += [
                                    "    if let registry = _context.registry {",
                                    "        registry.\(lowerCamel(e.name))(_context, \(call.joined(separator: ", ")))",
                                    "        return",
                                    "    }",
                                ]
                            }
                            let renderEvent: String?
                            switch (iface.name, e.name) {
                            case ("wl_callback", "done"): renderEvent = ".tick"
                            case ("wl_buffer", "release"): renderEvent = ".released"
                            case ("wp_presentation_feedback", "discarded"):
                                renderEvent = ".discarded"
                            case ("wp_presentation_feedback", "presented"):
                                renderEvent =
                                    ".presented(tv_sec_hi, tv_sec_lo, tv_nsec, refresh, flags)"
                            case ("wp_presentation_feedback", "sync_output"):
                                descriptors.append(
                                    "    if _context.target.render != nil { return }")
                                renderEvent = nil
                            default: renderEvent = nil
                            }
                            if let renderEvent {
                                descriptors.append(
                                    "    if let render = _context.target.render { render(_context.target.identity, \(renderEvent)); return }"
                                )
                            }
                            // Input passes a gate that the connection's thread asks.
                            let inputEvent: String? =
                                switch (iface.name, e.name) {
                                case ("wl_pointer", "enter"): ".pointerEntered"
                                case ("wl_pointer", "leave"): ".pointerLeft"
                                case ("wl_pointer", "axis_source"): ".axisSource(axis_source)"
                                case ("wl_pointer", "axis"):
                                    ".axis(time: time, vertical: axis == 0, value: _v_value)"
                                case ("wl_pointer", "axis_stop"): ".axisStop(time: time)"
                                case ("wl_pointer", "frame"): ".pointerFrame"
                                case ("wl_pointer", "axis_discrete"),
                                    ("wl_pointer", "axis_value120"),
                                    ("wl_pointer", "axis_relative_direction"):
                                    ".axisDetail"
                                case ("wl_pointer", _): ".pointerChanged"
                                case ("wl_touch", "down"): ".touchDown(id: id, x: _v_x, y: _v_y)"
                                case ("wl_touch", "motion"):
                                    ".touchMotion(time: time, id: id, x: _v_x, y: _v_y)"
                                case ("wl_touch", "up"): ".touchUp(time: time, id: id)"
                                case ("wl_touch", "cancel"): ".touchCancel"
                                case ("zwp_pointer_gesture_hold_v1", "begin"): ".hold(time: time)"
                                default: nil
                                }
                            if e.name == "configure",
                                [
                                    "xdg_surface", "zwlr_layer_surface_v1",
                                    "ext_session_lock_surface_v1",
                                ].contains(iface.name)
                            {
                                descriptors.append(
                                    "    let decision = _context.target.observeConfigure(serial)")
                                children.append("        target.deliveredConfigure = decision")
                            }
                            callback +=
                                descriptors + [
                                    "    let target = _context.target",
                                    inputEvent.map {
                                        "    _context.native.postInput(\($0), to: target) { session in"
                                    }
                                        ?? "    _context.native.post(\(charge(e.args, prefix: "_v_"))) { session in",
                                ] + children + [
                                    "        guard let h = target.owner as? any \(P)Events else { return }",
                                    "        h.\(esc(lowerCamel(e.name)))(\(args))",
                                    "    }",
                                ]
                        }
                        clientMembers.append(clientDeclaration(callback + ["}"]))
                    }

                    let dispatch = try ExtensionDeclSyntax(
                        "package extension \(raw: P)Client"
                    ) {
                        for member in clientMembers {
                            member
                        }
                    }
                    source.add(DeclSyntax(dispatch))
                    if iface.name != "xdg_wm_base" {
                        source.add(
                            clientDeclaration([
                                "package extension WaylandProxy where Interface == \(P)Client {",
                                "    func installListener(_ owner: any \(P)Events) throws(WaylandProxyError) {",
                                "        try installListener(owner: owner)",
                                "    }",
                                "}",
                            ]))
                    }
                    try source.write(
                        to: "\(dispatchDir)/\(P).swift",
                        header: [
                            "Generated by SwiftWaylandGen. Do not edit.",
                            "Typed client descriptor and event dispatch for \(iface.name).",
                        ])
                    emittedFileCount += 1
                }
            }
            FileHandle.standardError.write(
                "emitted client dispatch for \(emittedFileCount) interface(s)\n"
                    .data(using: .utf8)!)
        }
    }

    package static func resolveClosure(
        selected: [WaylandProtocol],
        searchDirectories: [String]
    ) throws -> [WaylandProtocol] {
        var index: [String: String] = [:]
        let fileManager = FileManager.default
        for directory in searchDirectories {
            guard let enumerator = fileManager.enumerator(atPath: directory) else { continue }
            for case let relativePath as String in enumerator where relativePath.hasSuffix(".xml") {
                let path = directory + "/" + relativePath
                let protocolDocument = try parseProtocol(path)
                for interface in protocolDocument.defines where index[interface] == nil {
                    index[interface] = path
                }
            }
        }

        var closure = selected
        var closureNames = Set(selected.map(\.name))
        var allDefined = Set(selected.flatMap(\.defines))
        var worklist = selected
        while let protocolDocument = worklist.popLast() {
            for reference in protocolDocument.references where !allDefined.contains(reference) {
                guard let dependencyPath = index[reference] else {
                    throw WaylandGeneratorDiagnostic(
                        path: protocolDocument.xmlPath,
                        context: reference,
                        problem:
                            "referenced interface is not defined by the selected closure or search directories"
                    )
                }
                let dependency = try parseProtocol(dependencyPath)
                guard !closureNames.contains(dependency.name), !dependency.name.isEmpty else {
                    continue
                }
                closure.append(dependency)
                closureNames.insert(dependency.name)
                allDefined.formUnion(dependency.defines)
                worklist.append(dependency)
            }
        }
        return closure
    }

    package static func validate(protocols: [WaylandProtocol]) throws {
        let supportedArgumentTypes: Set<String> = [
            "int", "uint", "fixed", "string", "object", "new_id", "array", "fd",
        ]
        var interfaces: [String: (protocolDocument: WaylandProtocol, interface: WaylandInterface)] =
            [:]
        var generatedNames: [String: String] = [:]

        for protocolDocument in protocols {
            for interface in protocolDocument.interfaces {
                if interfaces[interface.name] != nil {
                    throw WaylandGeneratorDiagnostic(
                        path: protocolDocument.xmlPath,
                        context: interface.name,
                        problem: "interface is defined more than once")
                }
                interfaces[interface.name] = (protocolDocument, interface)

                let generatedName = swiftTypeName(interface.name)
                if let existing = generatedNames[generatedName] {
                    throw WaylandGeneratorDiagnostic(
                        path: protocolDocument.xmlPath,
                        context: interface.name,
                        problem: "generated Swift name '\(generatedName)' collides with \(existing)"
                    )
                }
                generatedNames[generatedName] = interface.name
            }
        }

        for protocolDocument in protocols {
            for interface in protocolDocument.interfaces {
                let enumerationNames = Set(interface.enumerations.map(\.name))
                for enumeration in interface.enumerations {
                    for entry in enumeration.entries where !isSupportedEnumValue(entry.value) {
                        throw WaylandGeneratorDiagnostic(
                            path: protocolDocument.xmlPath,
                            context: "\(interface.name).\(enumeration.name).\(entry.name)",
                            problem: "unsupported enum value expression '\(entry.value)'")
                    }
                }

                for (messageKind, messages) in [
                    ("request", interface.requests),
                    ("event", interface.events),
                ] {
                    for message in messages {
                        for argument in message.arguments {
                            let context = "\(interface.name).\(message.name).\(argument.name)"
                            guard supportedArgumentTypes.contains(argument.type) else {
                                throw WaylandGeneratorDiagnostic(
                                    path: protocolDocument.xmlPath,
                                    context: context,
                                    problem:
                                        "unsupported \(messageKind) argument type '\(argument.type)'"
                                )
                            }
                            if argument.type == "new_id", argument.interface == nil,
                                !(interface.name == "wl_registry" && message.name == "bind")
                            {
                                throw WaylandGeneratorDiagnostic(
                                    path: protocolDocument.xmlPath,
                                    context: context,
                                    problem: "untyped new_id is supported only for wl_registry.bind"
                                )
                            }
                            guard let enumReference = argument.enumName else { continue }
                            let components = enumReference.split(
                                separator: ".", omittingEmptySubsequences: false)
                            let enumInterface: String
                            let enumName: String
                            switch components.count {
                            case 1:
                                enumInterface = interface.name
                                enumName = String(components[0])
                            case 2:
                                enumInterface = String(components[0])
                                enumName = String(components[1])
                            default:
                                throw WaylandGeneratorDiagnostic(
                                    path: protocolDocument.xmlPath,
                                    context: context,
                                    problem: "invalid enum reference '\(enumReference)'")
                            }

                            guard let targetInterface = interfaces[enumInterface]?.interface,
                                targetInterface.enumerations.contains(where: { $0.name == enumName }
                                )
                            else {
                                let localExists =
                                    enumInterface == interface.name
                                    && enumerationNames.contains(enumName)
                                guard localExists else {
                                    throw WaylandGeneratorDiagnostic(
                                        path: protocolDocument.xmlPath,
                                        context: context,
                                        problem: "unresolved enum reference '\(enumReference)'")
                                }
                                continue
                            }
                            guard argument.type == "int" || argument.type == "uint" else {
                                throw WaylandGeneratorDiagnostic(
                                    path: protocolDocument.xmlPath,
                                    context: context,
                                    problem:
                                        "enum reference is attached to non-integer type '\(argument.type)'"
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private static func swiftTypeName(_ name: String) -> String {
        name.split(separator: "_")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined()
    }

    private static func isSupportedEnumValue(_ value: String) -> Bool {
        if value.hasPrefix("0x") {
            return value.count > 2 && value.dropFirst(2).allSatisfy(\.isHexDigit)
        }
        return !value.isEmpty && value.allSatisfy(\.isNumber)
    }
}
