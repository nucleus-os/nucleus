import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Exercise the registry reader independently of the vendored registry and C importer.
func checkRegistry(in directory: URL) throws {
    let fixture = """
        <registry>
          <types>
            <type category="struct" name="VkInfo" structextends="VkRoot" allowduplicate="true">
              <member values="VK_INFO"><type>VkStructureType</type> <name>sType</name></member>
              <member len="count" optional="false,true">const <type>char</type>* const* <name>names</name></member>
              <member><type>float</type> <name>matrix</name>[4][4]</member>
            </type>
          </types>
          <enums name="VkResult" type="enum"><enum name="VK_SUCCESS" value="0"/></enums>
          <enums name="VkBigFlagBits" type="bitmask" bitwidth="64">
            <enum name="VK_BIG_HIGH_BIT" value="0x8000000000000000"/>
          </enums>
          <commands>
            <command successcodes="VK_SUCCESS" errorcodes="VK_ERROR_TEST">
              <proto><type>VkResult</type> <name>vkProbe</name></proto>
              <param externsync="true"><type>VkDevice</type> <name>device</name></param>
            </command>
            <command name="vkProbeEXT" alias="vkProbe"/>
          </commands>
          <extensions>
            <extension name="VK_EXT_probe" number="2" type="device" supported="vulkan" promotedto="VK_VERSION_1_2">
              <require><command name="vkProbeEXT"/>
                <enum extends="VkResult" name="VK_ERROR_TEST" offset="3" dir="-"/>
              </require>
            </extension>
            <extension name="VK_SC_other" supported="vulkansc" number="3">
              <require><command name="vkAbsent"/></require>
            </extension>
          </extensions>
        </registry>
        """
    let document = try XMLDocument(xmlString: fixture)
    guard let root = document.rootElement() else { fail("invalid registry fixture") }
    var model = parseRegistry(root)
    mergeEnumFields(&model)
    guard model.decls.count == 5, case .aggregate(let info) = model.decls[0].type,
        info.allowsDuplicates, info.chainRoots == ["VkRoot"], info.members.count == 3,
        info.members[0].values == "VK_INFO", info.members[1].pointerDepth == 2,
        info.members[1].optional == [false, true], info.members[1].length == "count",
        info.members[1].constLevels == [true, true, false], info.members[2].arrays == ["4", "4"],
        case .enumeration(let result) = model.decls[1].type,
        result.fields.last?.value == .int(-1_000_001_003),
        case .enumeration(let flags) = model.decls[2].type,
        flags.fields.first?.value == .bitVector(1 << 63),
        case .command(let command) = model.decls[3].type,
        command.result.type == "VkResult", command.success == ["VK_SUCCESS"],
        command.errors == ["VK_ERROR_TEST"], command.parameters.first?.synchronization == "true",
        model.extensions.count == 1, model.extensions[0].promotion == "VK_VERSION_1_2"
    else { fail("unexpected Vulkan registry interpretation") }

    // A failed generation must name the offending declaration before writing any output.
    let input = directory.appendingPathComponent("invalid.xml")
    let output = directory.appendingPathComponent("invalid.swift")
    for (before, after, diagnostic) in [
        (
            "<enum name=\"VK_SUCCESS\"",
            "<enum name=\"VK_SUCCESS\" value=\"0\"/><enum name=\"VK__SUCCESS\"",
            "VK__SUCCESS: conflicting member"
        ),
        ("value=\"0\"", "value=\"unknown\"", "VK_SUCCESS: unsupported integer"),
        ("alias=\"vkProbe\"", "alias=\"vkProbeEXT\"", "vkProbeEXT: alias cycle"),
        ("alias=\"vkProbe\"", "alias=\"vkMissing\"", "vkProbeEXT: unresolved command vkMissing"),
        (
            "VK_ERROR_TEST\" offset=\"3\"", "VK_SUCCESS\" offset=\"3\"",
            "VK_SUCCESS: conflicting values"
        ),
    ] {
        try fixture.replacingOccurrences(of: before, with: after).write(
            to: input, atomically: true, encoding: .utf8)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [input.path, output.path]
        let errors = Pipe()
        child.standardError = errors
        try child.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        let message = String(decoding: data, as: UTF8.self)
        guard child.terminationStatus == 1, message.contains(diagnostic),
            !FileManager.default.fileExists(atPath: output.path)
        else { fail("expected \(diagnostic), received \(message)") }
    }
}
