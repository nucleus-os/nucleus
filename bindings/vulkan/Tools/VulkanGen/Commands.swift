// Renders the typed calls that record and submit command buffers.
//
// A call has its C function's arguments, less what they already determine: a
// count comes from its array, and a structure the function only reads is
// spelled as its members. It adds no storage of its own but that structure,
// on the caller's stack for the duration of the call.

/// The commands with typed calls. Add one with its first consumer.
private let encodingCommands = [
    "vkBeginCommandBuffer", "vkEndCommandBuffer", "vkCmdPipelineBarrier2", "vkCmdCopyImage",
    "vkCmdCopyBufferToImage", "vkCmdCopyImageToBuffer", "vkQueueSubmit2",
]

/// The array elements those calls read, with initializers that set the
/// structure type and take typed flags and handles.
private let encodingElements = [
    "VkMemoryBarrier2", "VkImageMemoryBarrier2", "VkSemaphoreSubmitInfo",
    "VkCommandBufferSubmitInfo",
]

/// How a Swift call spells a C function's arguments.
private struct Call {
    /// The Swift parameters, in the C function's order.
    var parameters: [String] = []
    /// The spans whose storage the call borrows.
    var spans: [String] = []
    /// The statements that fill a flattened structure.
    var setup: [String] = []
    /// The C function's arguments.
    var arguments: [String] = []
}

extension Emitter {
    func renderEncoding() {
        out += """
            extension VK {
                /// The functions that record and submit command buffers, resolved
                /// once for one device. A call through it looks nothing up.
                @safe package struct EncodingCommands: @unchecked Sendable {

            """
        for name in encodingCommands { out += "        package let \(name): PFN_\(name)\n" }
        out += """

                    /// Nil when `table` lacks any of the functions.
                    package init?(_ table: DeviceDispatch) {

            """
        for name in encodingCommands {
            out += "            guard let \(name) = unsafe table.\(name) else { return nil }\n"
            out += "            unsafe self.\(name) = \(name)\n"
        }
        out += "        }\n    }\n}\n"

        for name in encodingCommands { renderCall(name) }
        for name in encodingElements { renderElement(name) }
    }

    private func renderCall(_ command: String) {
        let signature = signature(command)
        // A command recorded into a command buffer belongs to the scope that
        // records it, which supplies the buffer.
        let recorded = command.hasPrefix("vkCmd")
        var parameters = signature.parameters
        if recorded {
            guard parameters.first?.type == "VkCommandBuffer", parameters[0].pointerDepth == 0
            else { fail("\(command): does not record into a command buffer") }
            parameters.removeFirst()
        }
        var call = Call()
        lower(parameters, of: command, into: &call)
        if recorded {
            call.arguments.insert("commandBuffer.raw", at: 0)
        } else {
            // The object the call acts on, as its first argument reads.
            call.parameters[0] = "_ " + call.parameters[0]
        }

        let result: String
        switch signature.result.type {
        case "void": result = ""
        case "VkResult": result = " -> VkResult"
        default: fail("\(command): unsupported result \(signature.result.type)")
        }
        let stem = command.dropFirst(recorded ? 5 : 2)
        let name = stem.prefix(1).lowercased() + stem.dropFirst()
        out += "extension \(recorded ? "VulkanRecording" : "VK.EncodingCommands") {\n"
        out += "    /// `\(command)`. Every handle must be live and used as Vulkan requires.\n"
        out += "    @unsafe package func \(name)(\(call.parameters.joined(separator: ", ")))"
        out += "\(result) {\n"
        for span in call.spans {
            out += "        return \(span).withUnsafeBufferPointer { \(span)Storage in\n"
        }
        for line in call.setup { out += "        \(line)\n" }
        out += "        return unsafe \(recorded ? "commands." : "")\(command)("
        out += "\(call.arguments.joined(separator: ", ")))\n"
        for _ in call.spans { out += "        }\n" }
        out += "    }\n}\n"
    }

    /// Spells a function's parameters as Swift parameters and C arguments.
    private func lower(_ fields: [Declarator], of owner: String, into call: inout Call) {
        for field in fields {
            guard field.arrays.isEmpty else { fail("\(owner).\(field.name): inline array") }
            if field.pointerDepth == 0,
                let array = fields.first(where: { $0.length == field.name && $0.pointerDepth > 0 })
            {
                // One structure, flattened below, is an array of one.
                call.arguments.append(
                    flattens(array) ? "1" : "UInt32(\(swiftName(array)).count)")
                continue
            }
            if field.pointerDepth == 0 {
                let (type, value) = scalar(field, of: owner)
                call.parameters.append("\(field.name): \(type)")
                call.arguments.append(value)
                continue
            }
            guard field.pointerDepth == 1, field.constLevels.first == true else {
                fail("\(owner).\(field.name): unsupported pointer")
            }
            if flattens(field) {
                guard call.setup.isEmpty, case .aggregate(let node)? = declMap[field.type],
                    let tag = node.members.first(where: { $0.name == "sType" })?.values
                else { fail("\(owner).\(field.name): cannot flatten \(field.type)") }
                call.setup.append("var info = unsafe \(field.type)()")
                call.setup.append("unsafe info.sType = \(tag)")
                // Without a length, a pointer is an extension the call omits.
                let members = node.members.filter {
                    $0.name != "sType" && ($0.pointerDepth == 0 || $0.length != nil)
                }
                for member in members {
                    // Lowered with its siblings in view, for its count.
                    lowerMember(member, among: members, of: field.type, into: &call)
                }
                call.arguments.append("&info")
                continue
            }
            guard field.length != nil else { fail("\(owner).\(field.name): unsupported pointer") }
            let name = swiftName(field)
            call.parameters.append("\(name): Span<\(field.type)>")
            call.spans.append(name)
            call.arguments.append("\(name)Storage.baseAddress")
        }
    }

    private func lowerMember(
        _ member: Declarator, among members: [Declarator], of owner: String, into call: inout Call
    ) {
        if member.pointerDepth == 0,
            let array = members.first(where: { $0.length == member.name })
        {
            call.setup.append(
                "unsafe info.\(member.name) = UInt32(\(swiftName(array)).count)")
            return
        }
        if member.pointerDepth == 0 {
            let (type, value) = scalar(member, of: owner)
            // The registry marks flags that may be empty as optional.
            let empty = member.optional.first == true && isBitmask(member.type) ? " = []" : ""
            call.parameters.append("\(member.name): \(type)\(empty)")
            call.setup.append("unsafe info.\(member.name) = \(value)")
            return
        }
        guard member.pointerDepth == 1, member.constLevels.first == true, !flattens(member) else {
            fail("\(owner).\(member.name): unsupported pointer")
        }
        let name = swiftName(member)
        call.parameters.append("\(name): Span<\(member.type)> = unsafe Span()")
        call.spans.append(name)
        call.setup.append("unsafe info.\(member.name) = \(name)Storage.baseAddress")
    }

    private func renderElement(_ name: String) {
        guard case .aggregate(let node)? = declMap[name], !node.isUnion,
            let tag = node.members.first(where: { $0.name == "sType" })?.values
        else { fail("\(name): not a tagged structure") }
        var parameters: [String] = []
        var assignments: [String] = []
        for member in node.members where member.name != "sType" && member.name != "pNext" {
            guard member.pointerDepth == 0, member.arrays.isEmpty else {
                fail("\(name).\(member.name): unsupported member")
            }
            let (type, value) = scalar(member, of: name)
            parameters.append("\(member.name): \(type)")
            assignments.append("        unsafe self.\(member.name) = \(value)\n")
        }
        out += "extension \(name) {\n"
        out += "    package init(\(parameters.joined(separator: ", "))) {\n"
        out += "        unsafe self.init()\n        unsafe self.sType = \(tag)\n"
        out += assignments.joined()
        out += "    }\n}\n"
    }

    // A structure that carries a type tag and arrays of its own is spelled as
    // its members. One without arrays is an element of the caller's.
    private func flattens(_ field: Declarator) -> Bool {
        guard field.pointerDepth == 1, case .aggregate(let node)? = declMap[field.type],
            node.members.contains(where: { $0.name == "sType" })
        else { return false }
        return field.length == nil || node.members.contains { $0.length != nil }
    }

    private func isBitmask(_ type: String) -> Bool {
        if case .bitmask? = declMap[type] { return true }
        return false
    }

    /// The Swift type and C value of a field passed by value. Flags and
    /// handles are typed; everything else keeps its C type.
    private func scalar(_ field: Declarator, of owner: String) -> (type: String, value: String) {
        switch declMap[field.type] {
        case .bitmask?: return ("VK.\(typeName(field.type))", "\(field.name).rawValue")
        case .handle?:
            return field.optional.first == true
                ? ("VK.\(typeName(field.type))?", "\(field.name)?.raw")
                : ("VK.\(typeName(field.type))", "\(field.name).raw")
        case .enumeration?, .aggregate?: return (field.type, field.name)
        case nil:
            let scalars = [
                "uint32_t": "UInt32", "int32_t": "Int32", "uint64_t": "UInt64", "float": "Float",
            ]
            guard let type = scalars[field.type] else {
                fail("\(owner).\(field.name): unsupported type \(field.type)")
            }
            return (type, field.name)
        default: fail("\(owner).\(field.name): unsupported type \(field.type)")
        }
    }

    /// A pointer's name without its Hungarian prefix.
    private func swiftName(_ field: Declarator) -> String {
        let name = field.name
        guard name.first == "p", let next = name.dropFirst().first, next.isUppercase else {
            return name
        }
        return name.dropFirst().prefix(1).lowercased() + name.dropFirst(2)
    }
}
