'use strict';

const Metro = require('metro');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

// Metro's own source map library, the one its serializer wrote `map` with.
const { composeSourceMaps } = require(
  require.resolve('metro-source-map', { paths: [path.dirname(require.resolve('metro'))] }),
);

function run(executable, args) {
  const result = spawnSync(executable, args, { stdio: 'inherit' });
  if (result.error) {
    throw result.error;
  }
  if (result.status !== 0) {
    throw new Error(`${path.basename(executable)} exited with status ${result.status}`);
  }
}

/**
 * Bundles the application at `projectRoot` from `entry` for platform
 * `nucleus` and compiles it to Hermes bytecode with `hermesc`.
 *
 * Writes `out` (the bytecode) and `out.map`, the source map from the
 * bytecode back to the application's sources, composed from Metro's map and
 * the compiler's.
 */
async function bundle({ projectRoot, entry, hermesc, out, dev, resetCache }) {
  if (!fs.existsSync(hermesc)) {
    throw new Error(`hermesc not found at ${hermesc}`);
  }
  const config = await Metro.loadConfig({ cwd: projectRoot, resetCache });
  const { code, map } = await Metro.runBuild(
    { ...config, reporter: { update() {} } },
    {
      entry,
      dev,
      minify: false,
      platform: 'nucleus',
      sourceMap: true,
      unstable_transformProfile: 'hermes-stable',
    },
  );

  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'nucleus-react-bundle-'));
  try {
    const source = path.join(work, 'bundle.js');
    fs.writeFileSync(source, code);

    // `-output-source-map` writes the compiler's map beside the output.
    const bytecode = path.join(work, 'bundle.hbc');
    run(hermesc, [
      '-emit-binary',
      '-O',
      '-max-diagnostic-width=80',
      '-w',
      '-output-source-map',
      '-out',
      bytecode,
      source,
    ]);

    fs.mkdirSync(path.dirname(out), { recursive: true });
    fs.copyFileSync(bytecode, out);
    const composed = composeSourceMaps([
      JSON.parse(map),
      JSON.parse(fs.readFileSync(`${bytecode}.map`, 'utf8')),
    ]);
    fs.writeFileSync(`${out}.map`, JSON.stringify(composed));
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

module.exports = { bundle };
