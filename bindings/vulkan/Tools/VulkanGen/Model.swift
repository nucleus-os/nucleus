// Registry semantics drive selection. Clang remains authoritative for the ABI.
struct Declarator {
    let name: String
    let type: String
    let spelling: String
    let pointerDepth: Int
    let constLevels: [Bool]
    let arrays: [String]
    let length: String?
    let optional: [Bool]
    let synchronization: String?
    let values: String?
}

struct Signature {
    let result: Declarator
    let parameters: [Declarator]
    let success: [String]
    let errors: [String]
    let synchronization: [String]
}

struct Aggregate {
    let isUnion: Bool
    let members: [Declarator]
    let chainRoots: [String]
    let allowsDuplicates: Bool
}

enum EnumValue: Equatable {
    case bitpos(Int)  // 1 << bitpos
    case bitVector(UInt64)  // combined flags & some vendor IDs (from value="0x..")
    case int(Int32)
    case alias(name: String)
}

struct EnumField {
    var name: String
    var value: EnumValue
}

struct EnumDecl {
    var fields: [EnumField]
    var bitwidth: Int
    var isBitmask: Bool
}

enum DeclType {
    case enumeration(EnumDecl)
    case bitmask(bitsEnum: String?, bitwidth: Int)
    case handle(isDispatchable: Bool, parents: [String])
    case aggregate(Aggregate)
    case command(Signature)
    case aliasType(name: String)  // alias → other_type
    case aliasCommand(name: String)  // alias → other_command
}

struct Decl {
    var name: String
    var type: DeclType
}

struct FeatureLevel {
    var major: UInt32
    var minor: UInt32
}

// Only the `.field` form of an enum extension is kept (new-api-constant extends
// feed api-constants, which this backend does not render).
struct EnumExtension {
    var extends: String
    var field: EnumField
}

struct Require {
    var extends: [EnumExtension]
    var commands: [String]
    var dependency: String?
}

struct Feature {
    var name: String
    var level: FeatureLevel
    var requires: [Require]
    var dependency: String?
}

enum ExtensionType { case instance, device, video }

struct Extension {
    var name: String
    var number: Int
    var extensionType: ExtensionType?
    var platform: String?
    var supported: String?
    var protection: String?
    var dependency: String?
    var promotion: String?
    var requires: [Require]
}

struct Registry {
    var decls: [Decl]
    var tags: [String]
    var features: [Feature]
    var extensions: [Extension]
}
