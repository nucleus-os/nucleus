'use strict';

const fs = require('fs');
const path = require('path');

// Resolved from this package, which depends on both, so an application's
// Babel configuration needs neither among its own dependencies.
const DEFAULT_PRESET = require.resolve('@react-native/babel-preset');
const REACT_COMPILER_PLUGIN = require.resolve('babel-plugin-react-compiler');

// This package is the Nucleus platform's implementation of React Native, so its
// own files reach React Native's internals the way React Native's own files
// do. The preset warns on such deep imports in development, which is right
// for an application's code and wrong for the platform's.
const PLATFORM_ROOT = fs.realpathSync(path.join(__dirname, '..')) + path.sep;

function makeNucleusBabelConfig(options = {}) {
  const { reactCompiler = true, reanimated = true, extraPlugins = [] } = options;

  const plugins = [];

  if (reactCompiler) {
    // React Compiler should run before other plugins.
    // Configure sources to exclude node_modules from compilation.
    plugins.push([
      REACT_COMPILER_PLUGIN,
      {
        sources: (filename) => {
          // Only compile app code, not node_modules
          return !filename.includes('node_modules');
        },
      },
    ]);
  }

  if (Array.isArray(extraPlugins) && extraPlugins.length > 0) {
    plugins.push(...extraPlugins);
  }

  if (reanimated) {
    // Worklets plugin transforms 'worklet' directives — must run last.
    plugins.push('react-native-worklets/plugin');
  }

  const config = {
    presets: [DEFAULT_PRESET],
    overrides: [
      {
        test: (filename) => filename != null && fs.realpathSync(filename).startsWith(PLATFORM_ROOT),
        presets: [[DEFAULT_PRESET, { disableDeepImportWarnings: true }]],
      },
    ],
  };

  if (plugins.length > 0) {
    config.plugins = plugins;
  }

  return config;
}

module.exports = {
  makeNucleusBabelConfig,
};
