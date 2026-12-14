import Foundation
import SwiftBasicFormat
import SwiftSyntax
import SwiftSyntaxBuilder

/// Deterministic Swift source assembly for generated protocol modules.
///
/// Emitters add syntax declarations rather than concatenating source text. The
/// only strings accepted here are identifier names already validated by the
/// generator's naming layer.
struct SwiftSourceFileBuilder {
    private var declarations: [DeclSyntax] = []

    /// Compiles the file only on Linux. A Linux-only module that a build for
    /// another platform still plans then compiles to nothing there.
    var linuxOnly = false

    mutating func addImport(_ module: String, packageAccess: Bool = false) {
        let modifiers: DeclModifierListSyntax =
            packageAccess
            ? [DeclModifierSyntax(name: .keyword(.package))]
            : []
        let declaration = ImportDeclSyntax(
            modifiers: modifiers,
            path: [
                ImportPathComponentSyntax(name: .identifier(module))
            ])
        declarations.append(DeclSyntax(declaration))
    }

    mutating func add(_ declaration: DeclSyntax) {
        declarations.append(declaration)
    }

    mutating func add<S: Sequence>(contentsOf newDeclarations: S)
    where S.Element == DeclSyntax {
        declarations.append(contentsOf: newDeclarations)
    }

    func rendered(header: [String]) -> String {
        var statements = CodeBlockItemListSyntax(
            declarations.map {
                CodeBlockItemSyntax(item: .decl($0))
            })
        if linuxOnly {
            let linux = FunctionCallExprSyntax(
                calledExpression: DeclReferenceExprSyntax(baseName: .identifier("os")),
                leftParen: .leftParenToken(),
                arguments: [
                    LabeledExprSyntax(
                        expression: DeclReferenceExprSyntax(baseName: .identifier("Linux")))
                ],
                rightParen: .rightParenToken())
            let guarded = IfConfigDeclSyntax(
                clauses: [
                    IfConfigClauseSyntax(
                        poundKeyword: .poundIfToken(),
                        condition: ExprSyntax(linux),
                        elements: .statements(statements))
                ])
            statements = [CodeBlockItemSyntax(item: .decl(DeclSyntax(guarded)))]
        }
        var source = SourceFileSyntax(
            statements: statements,
            endOfFileToken: .endOfFileToken())
        source.leadingTrivia = Trivia(
            pieces: header.flatMap {
                [.lineComment("// \($0)"), .newlines(1)]
            } + [.newlines(1)])
        return source.formatted(using: BasicFormat()).description
    }

    func write(to path: String, header: [String]) throws {
        try rendered(header: header).write(
            toFile: path, atomically: true, encoding: .utf8)
    }
}
