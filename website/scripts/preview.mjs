import { createServer } from 'node:http';
import { createRequestHandler } from './serve.mjs';

const port = 4173;
const server = createServer(createRequestHandler({ port }));
server.listen(port, '127.0.0.1', () => console.log(`Preview: http://127.0.0.1:${port}/`));
