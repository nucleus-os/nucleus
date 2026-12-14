import Foundation  // FoundationXML's XML node overlay depends on the umbrella module.

#if canImport(FoundationXML)
import FoundationXML
#endif

// Document order determines output order.
private let apiConstantsName = "API Constants"

extension XMLElement {
    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }
    // Char data of the first child element with the given tag (e.g. <name>X</name>).
    func charData(_ tag: String) -> String? { elements(forName: tag).first?.stringValue }
    func childElements() -> [XMLElement] {
        (children ?? []).compactMap { $0 as? XMLElement }
    }
}

func requiredByApi(_ elem: XMLElement) -> Bool {
    guard let apis = elem.attr("api") else { return true }
    return apis.split(separator: ",").contains("vulkan")
}

private func names(_ value: String?) -> [String] {
    value?.split(separator: ",").map(String.init) ?? []
}

private func declarator(_ element: XMLElement) -> Declarator {
    guard let name = element.charData("name"), let type = element.charData("type") else {
        fail("incomplete declarator: \(element.xmlString)")
    }
    // Keep the mixed XML text in order, excluding documentation.
    let spelling = (element.children ?? []).filter { $0.name != "comment" }
        .compactMap(\.stringValue).joined()
    let parts = spelling.components(separatedBy: "*")
    let arrays = spelling.components(separatedBy: "[").dropFirst().map {
        String($0.prefix { $0 != "]" })
    }
    return Declarator(
        name: name, type: type, spelling: spelling, pointerDepth: parts.count - 1,
        constLevels: parts.map { $0.split(whereSeparator: \.isWhitespace).contains("const") },
        arrays: arrays, length: element.attr("len") ?? element.attr("altlen"),
        optional: names(element.attr("optional")).map { $0 == "true" },
        synchronization: element.attr("externsync"), values: element.attr("values"))
}

func parseRegistry(_ root: XMLElement) -> Registry {
    var decls: [Decl] = []
    var tags: [String] = []
    var features: [Feature] = []
    var extensions: [Extension] = []

    parseDeclarations(root, &decls)
    parseTags(root, &tags)
    parseFeatures(root, &features)
    parseExtensions(root, &extensions)

    return Registry(decls: decls, tags: tags, features: features, extensions: extensions)
}

private func parseDeclarations(_ root: XMLElement, _ decls: inout [Decl]) {
    if let typesElem = root.elements(forName: "types").first {
        for ty in typesElem.elements(forName: "type") {
            guard requiredByApi(ty) else { continue }
            if let d = parseTypeDecl(ty) { decls.append(d) }
        }
    }
    parseEnums(root, &decls)
    if let commandsElem = root.elements(forName: "commands").first {
        for cmd in commandsElem.elements(forName: "command") {
            guard requiredByApi(cmd) else { continue }
            if let d = parseCommand(cmd) { decls.append(d) }
        }
    }
}

private func parseTypeDecl(_ ty: XMLElement) -> Decl? {
    guard let category = ty.attr("category") else { return nil }  // foreign: not rendered
    switch category {
    case "struct", "union":
        guard let name = ty.attr("name") else { fail("unnamed \(category)") }
        if let alias = ty.attr("alias") { return Decl(name: name, type: .aliasType(name: alias)) }
        return Decl(
            name: name,
            type: .aggregate(
                Aggregate(
                    isUnion: category == "union",
                    members: ty.elements(forName: "member").filter(requiredByApi).map(declarator),
                    chainRoots: names(ty.attr("structextends")),
                    allowsDuplicates: ty.attr("allowduplicate") == "true")))
    case "bitmask": return parseBitmaskType(ty)
    case "handle": return parseHandleType(ty)
    case "enum": return parseEnumAlias(ty)
    default: return nil  // C typedefs, function pointers and defines remain Clang-owned.
    }
}

private func parseBitmaskType(_ ty: XMLElement) -> Decl? {
    if let name = ty.attr("name") {
        guard let alias = ty.attr("alias") else { return nil }
        return Decl(name: name, type: .aliasType(name: alias))
    }
    guard let flagsType = ty.charData("type"), let name = ty.charData("name") else { return nil }
    let bitwidth: Int = flagsType == "VkFlags64" ? 64 : 32
    return Decl(
        name: name,
        type: .bitmask(bitsEnum: ty.attr("requires") ?? ty.attr("bitvalues"), bitwidth: bitwidth))
}

private func parseHandleType(_ ty: XMLElement) -> Decl? {
    if let name = ty.attr("name") {
        guard let alias = ty.attr("alias") else { return nil }
        return Decl(name: name, type: .aliasType(name: alias))
    }
    guard let name = ty.charData("name"), let handleType = ty.charData("type") else { return nil }
    return Decl(
        name: name,
        type: .handle(
            isDispatchable: handleType == "VK_DEFINE_HANDLE", parents: names(ty.attr("parent"))))
}

private func parseEnumAlias(_ elem: XMLElement) -> Decl? {
    guard let alias = elem.attr("alias"), let name = elem.attr("name") else { return nil }
    return Decl(name: name, type: .aliasType(name: alias))
}

private func parseEnums(_ root: XMLElement, _ decls: inout [Decl]) {
    for enums in root.elements(forName: "enums") {
        guard let name = enums.attr("name") else { continue }
        if name == apiConstantsName || !requiredByApi(enums) { continue }
        decls.append(Decl(name: name, type: .enumeration(parseEnumFields(enums))))
    }
}

private func parseEnumFields(_ elem: XMLElement) -> EnumDecl {
    let enumType = elem.attr("type") ?? "enum"
    let isBitmask = enumType == "bitmask"
    guard let bitwidth = Int(elem.attr("bitwidth") ?? "32"), [32, 64].contains(bitwidth) else {
        fail("invalid bit width for \(elem.attr("name") ?? "enum")")
    }
    var fields: [EnumField] = []
    for field in elem.elements(forName: "enum") {
        guard requiredByApi(field) else { continue }
        if let f = parseEnumField(field) { fields.append(f) }
    }
    return EnumDecl(fields: fields, bitwidth: bitwidth, isBitmask: isBitmask)
}

func parseEnumField(_ field: XMLElement) -> EnumField? {
    guard let name = field.attr("name") else { return nil }
    let value: EnumValue
    if let v = field.attr("value") {
        if v.hasPrefix("0x") || v.hasPrefix("0X") {
            guard let bits = UInt64(v.dropFirst(2), radix: 16) else {
                fail("\(name): invalid hex \(v)")
            }
            value = .bitVector(bits)
        } else {
            if let n = Int32(v) {
                value = .int(n)
            } else if let bits = UInt64(v) {
                value = .bitVector(bits)
            } else {
                fail("\(name): unsupported integer expression \(v)")
            }
        }
    } else if let bitpos = field.attr("bitpos"), let b = Int(bitpos) {
        value = .bitpos(b)
    } else if let alias = field.attr("alias") {
        value = .alias(name: alias)
    } else {
        fail("\(name): missing value, alias or bit position")
    }
    return EnumField(name: name, value: value)
}

private func parseCommand(_ elem: XMLElement) -> Decl? {
    if let alias = elem.attr("alias") {
        guard let name = elem.attr("name") else { return nil }
        return Decl(name: name, type: .aliasCommand(name: alias))
    }
    guard let proto = elem.elements(forName: "proto").first,
        let name = proto.charData("name")
    else { fail("command without prototype: \(elem.xmlString)") }

    let signature = Signature(
        result: declarator(proto),
        parameters: elem.elements(forName: "param").filter(requiredByApi).map(declarator),
        success: names(elem.attr("successcodes")), errors: names(elem.attr("errorcodes")),
        synchronization: elem.elements(forName: "implicitexternsyncparams")
            .flatMap { $0.elements(forName: "param") }.compactMap(\.stringValue))
    return Decl(name: name, type: .command(signature))
}

private func parseTags(_ root: XMLElement, _ tags: inout [String]) {
    guard let tagsElem = root.elements(forName: "tags").first else { return }
    for tag in tagsElem.elements(forName: "tag") {
        if let name = tag.attr("name") { tags.append(name) }
    }
}

private func splitFeatureLevel(_ ver: String, _ sep: Character) -> FeatureLevel {
    let parts = ver.split(separator: sep, omittingEmptySubsequences: false)
    guard parts.count == 2, let major = UInt32(parts[0]), let minor = UInt32(parts[1]) else {
        fail("invalid Vulkan version \(ver)")
    }
    return FeatureLevel(major: major, minor: minor)
}

private func parseFeatures(_ root: XMLElement, _ features: inout [Feature]) {
    for feature in root.elements(forName: "feature") {
        guard requiredByApi(feature) else { continue }
        guard let name = feature.attr("name"), let number = feature.attr("number") else { continue }
        var requires: [Require] = []
        for require in feature.elements(forName: "require") {
            guard requiredByApi(require) else { continue }
            requires.append(parseRequire(require, parentExtnumber: nil))
        }
        features.append(
            Feature(
                name: name, level: splitFeatureLevel(number, "."), requires: requires,
                dependency: feature.attr("depends")))
    }
}

private func enumExtOffsetToValue(_ extnumber: Int, _ offset: Int) -> Int {
    1_000_000_000 + (extnumber - 1) * 1000 + offset
}

private func parseEnumExtension(_ elem: XMLElement, _ parentExtnumber: Int?) -> EnumExtension? {
    guard let name = elem.attr("name") else { return nil }
    if name.hasSuffix("_SPEC_VERSION") || name.hasSuffix("_EXTENSION_NAME") { return nil }
    guard let extends = elem.attr("extends") else { return nil }  // new-api-constant: not rendered

    if let offsetStr = elem.attr("offset"), let offset = Int(offsetStr) {
        let extnumber = elem.attr("extnumber").flatMap { Int($0) }
        guard let actual = extnumber ?? parentExtnumber, (1...1_000_000).contains(actual),
            (0..<1000).contains(offset)
        else { fail("\(name): invalid extension offset") }
        var value = enumExtOffsetToValue(actual, offset)
        if elem.attr("dir") == "-" { value = -value }
        return EnumExtension(
            extends: extends,
            field: EnumField(name: name, value: .int(Int32(value))))
    }

    guard let field = parseEnumField(elem) else { return nil }
    return EnumExtension(extends: extends, field: field)
}

private func parseRequire(_ require: XMLElement, parentExtnumber: Int?) -> Require {
    var extends: [EnumExtension] = []
    var commands: [String] = []
    for child in require.childElements() {
        guard requiredByApi(child) else { continue }
        switch child.name {
        case "enum":
            if let ext = parseEnumExtension(child, parentExtnumber) { extends.append(ext) }
        case "command":
            if let name = child.attr("name") { commands.append(name) }
        default:
            break
        }
    }
    return Require(extends: extends, commands: commands, dependency: require.attr("depends"))
}

private func parseExtensions(_ root: XMLElement, _ extensions: inout [Extension]) {
    guard let extensionsElem = root.elements(forName: "extensions").first else { return }
    let protections = Dictionary(
        uniqueKeysWithValues: root.elements(forName: "platforms")
            .flatMap { $0.elements(forName: "platform") }.compactMap {
                element -> (String, String)? in
                guard let name = element.attr("name"), let protect = element.attr("protect") else {
                    return nil
                }
                return (name, protect)
            })
    for ext in extensionsElem.elements(forName: "extension") {
        guard requiredByApi(ext) else { continue }
        guard names(ext.attr("supported")).contains("vulkan") else { continue }
        if var e = parseExtension(ext) {
            if let platform = e.platform {
                guard let guardName = protections[platform] else {
                    fail("\(e.name): unknown platform \(platform)")
                }
                e.protection = guardName
            }
            extensions.append(e)
        }
    }
}

private func parseExtension(_ ext: XMLElement) -> Extension? {
    guard let name = ext.attr("name") else { return nil }
    let platform = ext.attr("platform")
    let isVideo = name.hasPrefix("vulkan_video_")

    let number: Int
    if isVideo {
        number = 0
    } else {
        guard let n = ext.attr("number").flatMap({ Int($0) }) else { return nil }
        number = n
    }

    let extType: ExtensionType?
    if isVideo {
        extType = .video
    } else if let t = ext.attr("type") {
        extType = t == "instance" ? .instance : (t == "device" ? .device : nil)
    } else {
        extType = nil
    }

    var requires: [Require] = []
    for require in ext.elements(forName: "require") {
        guard requiredByApi(require) else { continue }
        requires.append(parseRequire(require, parentExtnumber: number))
    }

    return Extension(
        name: name, number: number, extensionType: extType,
        platform: platform, supported: ext.attr("supported"),
        dependency: ext.attr("depends"), promotion: ext.attr("promotedto"), requires: requires
    )
}
