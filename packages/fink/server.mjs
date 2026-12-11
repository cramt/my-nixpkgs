// Fink's api is a Cloudflare Worker fetch handler; here it runs under plain Node.
// Caddy serves the built app itself and proxies only /api/* here, so the worker's ASSETS
// binding is never reached and isn't provided. Its own GitHub login is unused too: the
// token arrives from an auth proxy as X-Forwarded-Access-Token (see default.nix), so env stays empty.
//
// Hand-rolled rather than srvx or @hono/node-server: this is bundled against upstream's
// lockfile, which has neither, and this is all of the adapter there is.
import { createServer } from "node:http"
import { Readable } from "node:stream"
import worker from "./worker/index.ts"

const port = Number(process.env.PORT)
if (!Number.isInteger(port)) throw new Error("PORT must be set")
// Loopback by default; set HOST to listen elsewhere.
const host = process.env.HOST ?? "127.0.0.1"

createServer(async (req, res) => {
    try {
        const headers = new Headers()
        for (const [name, value] of Object.entries(req.headers)) {
            for (const v of [value].flat()) if (v !== undefined) headers.append(name, v)
        }
        // The worker compares Origin against its own URL for writes, so this must be the
        // public https origin, not the loopback hop.
        const proto = req.headers["x-forwarded-proto"] ?? "http"
        const hasBody = req.method !== "GET" && req.method !== "HEAD"
        const request = new Request(`${proto}://${req.headers.host}${req.url}`, {
            method: req.method,
            headers,
            body: hasBody ? Readable.toWeb(req) : undefined,
            duplex: "half",
        })
        const response = await worker.fetch(request, {})
        for (const [name, value] of response.headers) {
            if (name !== "set-cookie") res.setHeader(name, value)
        }
        const cookies = response.headers.getSetCookie()
        if (cookies.length > 0) res.setHeader("set-cookie", cookies)
        res.writeHead(response.status)
        if (response.body) Readable.fromWeb(response.body).pipe(res)
        else res.end()
    } catch (error) {
        console.error(error)
        if (!res.headersSent) res.writeHead(500)
        res.end()
    }
}).listen(port, host)
