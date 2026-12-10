# nucleus-lsp

A Claude Code plugin that gives agents in this checkout SourceKit-LSP:
diagnostics after each edit to a Swift, C, or C++ source, and the `LSP` tool's
definitions, references, symbols, and call hierarchies.

Claude Code loads it from `.claude/skills` once the folder is trusted. It runs
`collider lsp`, which needs the `collider` command that
`tools/collider setup --install` puts on `PATH`. `collider lsp` starts the host
role's SourceKit-LSP, which serves the frameworks through `collider bsp`, as
`.bsp/collider.json` names. Opening a module whose dependencies are not built
yet builds them first.
