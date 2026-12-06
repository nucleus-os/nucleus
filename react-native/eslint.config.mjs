// Flat ESLint config for the workspace (ESM)
// - React Compiler hooks via react-hooks recommended-latest
// - JS (Flow shims) and TS/TSX both parse through @babel/eslint-parser;
//   TypeScript 7 has no JavaScript compiler API for a TS-specific parser to use.
// - The parser never reads babel.config.js: that is Metro's Babel 7 bundle
//   configuration, and linting only needs syntax.

import { defineConfig } from 'eslint/config';
import reactHooks from 'eslint-plugin-react-hooks';
import babelParser from '@babel/eslint-parser';

export default defineConfig([
  {
    files: ['**/*.{js,jsx}'],
    languageOptions: {
      ecmaVersion: 'latest',
      sourceType: 'module',
      parser: babelParser,
      parserOptions: {
        requireConfigFile: false,
        babelOptions: {
          configFile: false,
          babelrc: false,
          plugins: ['@babel/plugin-syntax-flow', '@babel/plugin-transform-flow-strip-types'],
          parserOpts: { plugins: ['jsx'] },
        },
      },
    },
  },

  {
    files: ['**/*.ts'],
    languageOptions: {
      ecmaVersion: 'latest',
      sourceType: 'module',
      parser: babelParser,
      parserOptions: {
        requireConfigFile: false,
        babelOptions: {
          configFile: false,
          babelrc: false,
          parserOpts: { plugins: ['typescript'] },
        },
      },
    },
  },

  {
    files: ['**/*.tsx'],
    languageOptions: {
      ecmaVersion: 'latest',
      sourceType: 'module',
      parser: babelParser,
      parserOptions: {
        requireConfigFile: false,
        babelOptions: {
          configFile: false,
          babelrc: false,
          parserOpts: { plugins: ['typescript', 'jsx'] },
        },
      },
    },
  },

  // React Hooks rules (includes compiler-aware rules)
  reactHooks.configs.flat['recommended-latest'],

  // Ignores (match Prettier ignores and Nucleus shim files)
  {
    ignores: [
      'node_modules/**',
      'build/**',
      'target/**',
      'CMakeFiles/**',
      'third-party/**',
      'cpp/build/**',
      'tmp/**',
      'dist/**',
      '**/*.nucleus.js',
    ],
  },
]);
