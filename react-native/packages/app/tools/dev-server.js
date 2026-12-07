'use strict';

const Metro = require('metro');
const { createDevMiddleware } = require('@react-native/dev-middleware');
const launchEditor = require('launch-editor');
const { WebSocketServer } = require('ws');
const url = require('node:url');

/**
 * Metro's `/message` socket: the channel the development server and every
 * connected application share. A message without an `id` is a notification
 * (`reload`, `devMenu`) broadcast to every other client. A request addressed
 * to the server (`target: 'server'`) is answered: `getid` with the caller's
 * client id and `getpeers` with every other client's query parameters.
 */
function createMessageSocket() {
  const server = new WebSocketServer({ noServer: true });
  const clients = new Map();
  let nextId = 0;

  const send = (socket, message) => {
    if (socket.readyState === socket.OPEN) {
      socket.send(JSON.stringify({ version: 2, ...message }));
    }
  };

  server.on('connection', (socket, request) => {
    const clientId = `client#${nextId++}`;
    const { query } = url.parse(request.url ?? '', true);
    clients.set(clientId, { socket, query });
    socket.on('close', () => clients.delete(clientId));
    socket.on('message', (data) => {
      let message;
      try {
        message = JSON.parse(String(data));
      } catch {
        return;
      }
      if (message == null || message.version !== 2 || typeof message.method !== 'string') {
        return;
      }
      if (message.id === undefined) {
        for (const [id, client] of clients) {
          if (id !== clientId) {
            send(client.socket, { method: message.method, params: message.params });
          }
        }
        return;
      }
      if (message.target !== 'server') {
        send(socket, { id: message.id, error: 'only requests to the server are answered' });
        return;
      }
      if (message.method === 'getid') {
        send(socket, { id: message.id, result: clientId });
      } else if (message.method === 'getpeers') {
        const peers = {};
        for (const [id, client] of clients) {
          if (id !== clientId) {
            peers[id] = client.query;
          }
        }
        send(socket, { id: message.id, result: peers });
      } else {
        send(socket, { id: message.id, error: `unknown method ${message.method}` });
      }
    });
  });

  return {
    server,
    broadcast(method, params) {
      for (const { socket } of clients.values()) {
        send(socket, { method, params });
      }
    },
  };
}

/**
 * `GET /status`: the response React Native's tooling uses to tell a running
 * development server for a given project from anything else on the port.
 */
function statusMiddleware(projectRoot) {
  return (request, response, next) => {
    if (request.url !== '/status') {
      next();
      return;
    }
    response.setHeader('X-React-Native-Project-Root', projectRoot);
    response.end('packager-status:running');
  };
}

/**
 * `POST /open-stack-frame`: opens `file` at `lineNumber` in the developer's
 * editor, as LogBox's stack frames ask. `launch-editor` finds the running
 * editor, or the one `LAUNCH_EDITOR`, `VISUAL`, or `EDITOR` names.
 */
function openStackFrameMiddleware() {
  return (request, response, next) => {
    if (request.method !== 'POST' || request.url !== '/open-stack-frame') {
      next();
      return;
    }
    let body = '';
    request.setEncoding('utf8');
    request.on('data', (chunk) => {
      body += chunk;
    });
    request.on('end', () => {
      let frame;
      try {
        frame = JSON.parse(body);
      } catch {
        frame = null;
      }
      if (typeof frame?.file !== 'string' || frame.file === '') {
        response.statusCode = 400;
        response.end('a stack frame needs a file');
        return;
      }
      const line = Number.isInteger(frame.lineNumber) ? frame.lineNumber : 1;
      launchEditor(`${frame.file}:${line}`, (file, error) => {
        console.warn(
          `nucleus-react: could not open ${file} in an editor${error ? `: ${error}` : ''}`,
        );
      });
      response.end('OK');
    });
  };
}

/**
 * Serves the application at `projectRoot` from Metro with React Native's
 * development middleware: bundles and source maps, `/hot` for Fast Refresh,
 * `/symbolicate`, `/message` for reload and the developer menu,
 * `/open-stack-frame`, `/status`, and the debugger endpoints. Resolves once the server is listening; it then runs until the
 * process ends.
 */
async function startDevServer({ projectRoot, host, port, resetCache, interactive }) {
  const config = await Metro.loadConfig({ cwd: projectRoot, port, resetCache });
  const serverUrl = url.format({ protocol: 'http', hostname: host, port: config.server.port });
  const messageSocket = createMessageSocket();
  const { middleware, websocketEndpoints } = createDevMiddleware({
    serverBaseUrl: serverUrl,
    logger: console,
  });

  const terminal = new Metro.Terminal(process.stdout);
  const reporter = new Metro.TerminalReporter(terminal);
  const { httpServer } = await Metro.runServer(
    { ...config, reporter },
    {
      host,
      // A development server watches its sources whatever the environment:
      // Metro otherwise stops watching when it detects CI, and Fast Refresh
      // then never sees an edit.
      watch: true,
      unstable_extraMiddleware: [
        statusMiddleware(projectRoot),
        openStackFrameMiddleware(),
        middleware,
      ],
      websocketEndpoints: {
        ...websocketEndpoints,
        '/message': messageSocket.server,
      },
    },
  );

  const address = httpServer.address();
  const listening = url.format({ protocol: 'http', hostname: host, port: address.port });
  console.info(`nucleus-react: serving ${projectRoot} at ${listening}`);

  if (interactive) {
    console.info(
      'nucleus-react: press r to reload connected applications, d for their developer menu, ' +
        'Ctrl-C to stop',
    );
    process.stdin.setRawMode(true);
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (key) => {
      if (key === '\u0003') {
        process.exit(0);
      } else if (key === 'r') {
        console.info('nucleus-react: reloading connected applications');
        messageSocket.broadcast('reload');
      } else if (key === 'd') {
        console.info('nucleus-react: opening the developer menu of connected applications');
        messageSocket.broadcast('devMenu');
      }
    });
  }
  return httpServer;
}

module.exports = { startDevServer, createMessageSocket };
