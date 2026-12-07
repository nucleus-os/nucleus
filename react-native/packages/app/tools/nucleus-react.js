#!/usr/bin/env node
'use strict';

/**
 * `nucleus-react`: serve or bundle a Nucleus React Native application.
 *
 *   nucleus-react start  [--project-root <dir>] [--host <host>] [--port <port>]
 *                        [--reset-cache]
 *   nucleus-react bundle --entry <file> --hermesc <path> --out <file.hbc>
 *                        [--project-root <dir>] [--dev] [--reset-cache]
 *
 * Both read the application's `metro.config.js` from the project root, which
 * defaults to the working directory, and bundle for platform `nucleus`.
 */

const { parseArgs } = require('node:util');
const path = require('node:path');

const usage = `usage:
  nucleus-react start  [--project-root <dir>] [--host <host>] [--port <port>] [--reset-cache]
  nucleus-react bundle --entry <file> --hermesc <path> --out <file.hbc>
                       [--project-root <dir>] [--dev] [--reset-cache]`;

function fail(message) {
  console.error(`nucleus-react: ${message}\n${usage}`);
  process.exit(2);
}

async function main(argv) {
  const [command, ...rest] = argv;
  const options = {
    'project-root': { type: 'string' },
    'reset-cache': { type: 'boolean', default: false },
  };
  if (command === 'start') {
    const { values } = parseArgs({
      args: rest,
      options: {
        ...options,
        host: { type: 'string', default: 'localhost' },
        port: { type: 'string', default: '8081' },
      },
    });
    const port = Number(values.port);
    if (!Number.isInteger(port) || port < 0 || port > 65535) {
      fail(`invalid port ${values.port}`);
    }
    const { startDevServer } = require('./dev-server');
    await startDevServer({
      projectRoot: path.resolve(values['project-root'] ?? process.cwd()),
      host: values.host,
      port,
      resetCache: values['reset-cache'],
      interactive: process.stdin.isTTY === true,
    });
    return;
  }
  if (command === 'bundle') {
    const { values } = parseArgs({
      args: rest,
      options: {
        ...options,
        entry: { type: 'string' },
        hermesc: { type: 'string' },
        out: { type: 'string' },
        dev: { type: 'boolean', default: false },
      },
    });
    for (const required of ['entry', 'hermesc', 'out']) {
      if (values[required] == null) {
        fail(`bundle requires --${required}`);
      }
    }
    const projectRoot = path.resolve(values['project-root'] ?? process.cwd());
    const { bundle } = require('./bundle');
    await bundle({
      projectRoot,
      entry: path.resolve(projectRoot, values.entry),
      hermesc: path.resolve(values.hermesc),
      out: path.resolve(values.out),
      dev: values.dev,
      resetCache: values['reset-cache'],
    });
    return;
  }
  fail(command == null ? 'missing command' : `unknown command ${command}`);
}

main(process.argv.slice(2)).catch((error) => {
  console.error(`nucleus-react: ${error.stack ?? error}`);
  process.exit(1);
});
