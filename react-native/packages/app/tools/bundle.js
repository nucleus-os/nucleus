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
 * Where an asset's file for `scale` goes beside the bundle: the path React
 * Native's iOS asset resolver looks for it at, relative to the bundle's
 * directory.
 */
function assetDestination(asset, scale) {
  const suffix = scale === 1 ? '' : `@${scale}x`;
  const directory = asset.httpServerLocation.slice(1);
  return `${directory}/${asset.name}${suffix}.${asset.type}`.replace(/\.\.\//g, '_');
}

/**
 * Bundles the application at `projectRoot` from `entry` for platform
 * `nucleus` and compiles it to Hermes bytecode with `hermesc`.
 *
 * Writes `out` (the bytecode); `out.map`, the source map from the bytecode
 * back to the application's sources, composed from Metro's map and the
 * compiler's; and each image the application `require`s, at every scale,
 * beside `out` where React Native resolves bundled assets.
 */
async function bundle({ projectRoot, entry, hermesc, out, dev, resetCache }) {
  if (!fs.existsSync(hermesc)) {
    throw new Error(`hermesc not found at ${hermesc}`);
  }
  const config = await Metro.loadConfig({ cwd: projectRoot, resetCache });
  const { code, map, assets } = await Metro.runBuild(
    { ...config, reporter: { update() {} } },
    {
      entry,
      assets: true,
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
    for (const asset of assets) {
      asset.scales.forEach((scale, index) => {
        const destination = path.join(path.dirname(out), assetDestination(asset, scale));
        fs.mkdirSync(path.dirname(destination), { recursive: true });
        fs.copyFileSync(asset.files[index], destination);
      });
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

module.exports = { bundle };
