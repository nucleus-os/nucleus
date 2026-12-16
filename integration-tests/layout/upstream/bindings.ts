// Exercise the release's actual header parser and allowlist. The upstream
// build frontend also installs packages and compiles the provider, which
// Collider has separate inputs and actions for.
import { join } from "node:path"
import { mkdir } from "node:fs/promises"

const [packages, clang] = Bun.argv.slice(2)
const layout = join(packages, "nitro-ui-layout")
const { default: config } = await import(join(layout, "ffi.config.ts"))
const { generateBindings } = await import(join(packages, "nitro-ffigen/src/generate.ts"))
const files = await generateBindings({ ...config, clang }, layout)
const output = join(process.cwd(), "Generated")
await mkdir(output)
for (const [name, source] of Object.entries(files)) {
    await Bun.write(join(output, name), source as string)
}
