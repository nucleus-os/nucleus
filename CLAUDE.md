@AGENTS.md

## Claude Code

- Use `Edit` for existing files and `Write` for new files. Prefer targeted
  edits over whole-file replacement.
- For manual file changes, use `Bash` only to delete or rename a file
  when no native editing tool supports the operation.
- The repository's `nucleus-lsp` plugin starts SourceKit-LSP for Swift, C, and
  C++ and gopls for Collider's Go. Use the `LSP` tool for symbols:
  definitions, references, callers, implementations, and types on hover.
  When it is deferred, load it with `ToolSearch("select:LSP")` before the
  first symbol query rather than falling back to grep.
  Grep for text: comments, documents, task names, and flags.
- Fix the diagnostics reported after an edit before moving on. They cover the
  edited file only, so confirm a change other modules consume with
  `collider build`.
- Swift references and workspace symbols read SourceKit-LSP's background
  index, which takes a full first pass in each checkout; until it finishes,
  an empty result proves nothing, so grep to confirm. gopls answers at once.
