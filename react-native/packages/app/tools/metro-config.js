'use strict';

const fs = require('fs');
const path = require('path');

function resolveFrom(moduleId, root) {
  return require.resolve(moduleId, { paths: [root] });
}

function requireFrom(moduleId, root) {
  return require(resolveFrom(moduleId, root));
}

function resolveOptionalFrom(moduleId, root) {
  try {
    return resolveFrom(moduleId, root);
  } catch {
    return null;
  }
}

/** The real directory of the package `moduleId` resolves to from `root`. */
function resolvePackageDir(moduleId, root) {
  return fs.realpathSync(path.dirname(resolveFrom(`${moduleId}/package.json`, root)));
}

function isInside(child, parent) {
  const relative = path.relative(parent, child);
  return relative === '' || (!relative.startsWith('..') && !path.isAbsolute(relative));
}

/**
 * The directories outside the application that its dependencies really live
 * in. Bun's isolated layout and workspace links put a package's files
 * somewhere other than under the application's `node_modules`, and Metro
 * only serves files under the project root or a watch folder. A store
 * (`node_modules/.bun`, `node_modules/.pnpm`) is watched whole; a linked
 * workspace package is watched by itself.
 */
function dependencyWatchFolders(appRoot) {
  const nodeModules = path.join(appRoot, 'node_modules');
  const realAppRoot = fs.realpathSync(appRoot);
  const folders = new Set();
  const visit = (entry) => {
    let real;
    try {
      real = fs.realpathSync(entry);
    } catch {
      return;
    }
    if (isInside(real, realAppRoot)) {
      return;
    }
    const store = real.match(/^(.*[\\/]node_modules[\\/]\.(?:bun|pnpm))[\\/]/);
    folders.add(store ? store[1] : real);
  };
  if (!fs.existsSync(nodeModules)) {
    return [];
  }
  for (const name of fs.readdirSync(nodeModules)) {
    if (name.startsWith('.')) {
      continue;
    }
    const entry = path.join(nodeModules, name);
    if (name.startsWith('@')) {
      for (const scoped of fs.readdirSync(entry)) {
        visit(path.join(entry, scoped));
      }
    } else {
      visit(entry);
    }
  }
  return [...folders].sort();
}

/**
 * The Metro configuration of a Nucleus React Native application.
 *
 * The application is the project root. Modules resolve from its own
 * `node_modules`, in npm's hoisted layout or Bun's isolated one, and the real
 * directories its dependencies resolve to are watched so Metro can serve and
 * hot-reload them.
 *
 * Usage, in the application's `metro.config.js`:
 *   const {makeMetroConfig} = require('@nucleus-os/app/tools/metro-config');
 *   module.exports = makeMetroConfig(__dirname);
 */
function makeMetroConfig(appRoot) {
  const nucleusRoot = path.dirname(__dirname);
  const reactNativeRoot = resolvePackageDir('react-native', appRoot);

  const { getDefaultConfig, mergeConfig } = requireFrom('@react-native/metro-config', nucleusRoot);
  const { withNucleusResolver } = requireFrom('@nucleus-os/metro-resolver', nucleusRoot);

  const baseConfig = getDefaultConfig(appRoot);
  const defaultSourceExts = baseConfig.resolver?.sourceExts || [];

  const config = mergeConfig(baseConfig, {
    projectRoot: appRoot,
    watchFolders: dependencyWatchFolders(appRoot),
    resolver: {
      nodeModulesPaths: [path.join(appRoot, 'node_modules')],
      // Babel injects its runtime helpers into the application's own modules,
      // and the application does not depend on them; they resolve from here
      // when the application's layout does not hoist them.
      extraNodeModules: {
        '@babel/runtime': resolvePackageDir('@babel/runtime', nucleusRoot),
      },
      platforms: ['nucleus', 'ios', 'native', 'android'],
      sourceExts: Array.from(
        new Set([...defaultSourceExts, 'ts', 'tsx', 'nucleus.ts', 'nucleus.tsx']),
      ),
      // Watchman is not a Nucleus prerequisite; Metro's own watcher serves
      // every platform the application builds on.
      useWatchman: false,
    },
    serializer: {
      getModulesRunBeforeMainModule: () => [resolveFrom('react-native/setup-env', appRoot)],
    },
  });

  const shims = {
    'react-native-safe-area-context': {
      path: path.join(nucleusRoot, 'src', 'shims', 'react-native-safe-area-context.nucleus.tsx'),
    },
  };

  let result = withNucleusResolver(config, {
    reactNativeRoot,
    nucleusRoot,
    shims,
  });

  const reanimatedMetroPath = resolveOptionalFrom('react-native-reanimated/metro-config', appRoot);
  if (reanimatedMetroPath) {
    const { wrapWithReanimatedMetroConfig } = require(reanimatedMetroPath);
    result = wrapWithReanimatedMetroConfig(result);
  }

  return result;
}

module.exports = { makeMetroConfig };
