import { createServer } from "node:http";
import type { OpenTideConstants } from "../index.js";
import { handleRoute } from "../http/routes.js";

/** Keep the CLI's open client alive until its local HTTP listener is stopped. */
export async function runServe(client: OpenTideConstants, port: number): Promise<void> {
    await new Promise<void>((resolve, reject) => {
        const server = createServer((incoming, outgoing) => {
            const respond = async (): Promise<void> => {
                const headers = new Headers();
                for (let index = 0; index < incoming.rawHeaders.length; index += 2) {
                    headers.append(incoming.rawHeaders[index], incoming.rawHeaders[index + 1]);
                }
                const request = new Request(new URL(incoming.url ?? "/", "http://127.0.0.1"), {
                    method: incoming.method, headers,
                });
                const response = await handleRoute(request, { getClient: async () => client })
                    ?? new Response("Not found\n", { status: 404 });
                outgoing.writeHead(response.status, Object.fromEntries(response.headers));
                outgoing.end(Buffer.from(await response.arrayBuffer()));
            };
            void respond().catch(() => {
                if (!outgoing.headersSent) outgoing.writeHead(500);
                outgoing.end("Internal server error\n");
            });
        });
        const cleanup = (): void => {
            process.off("SIGINT", stop);
            process.off("SIGTERM", stop);
        };
        const stop = (): void => {
            cleanup();
            server.close((error) => error ? reject(error) : resolve());
            server.closeIdleConnections();
        };
        server.once("error", (error) => {
            cleanup();
            reject(error);
        });
        process.once("SIGINT", stop);
        process.once("SIGTERM", stop);
        server.listen(port, "127.0.0.1", () => {
            const address = server.address();
            if (address !== null && typeof address !== "string") {
                process.stdout.write(`Listening on http://127.0.0.1:${address.port}\n`);
            }
        });
    });
}
