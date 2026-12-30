import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { mkdir, readdir, readFile, stat, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { homedir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";

const PORT = 4173;
const folder = join(homedir(), ".paper-to-iphone");
const frames = join(homedir(), "paper-mirror");
const page = await readFile(new URL("viewer.html", import.meta.url));

const phones = new Set();
let current;
let link;

async function listFrames() {
  const names = (await readdir(frames)).filter((name) => name.endsWith(".png"));
  const files = await Promise.all(names.map(async (name) => ({ name, time: (await stat(join(frames, name))).mtimeMs })));
  return files.sort((a, b) => b.time - a.time).slice(0, 30).map((file) => file.name);
}

function report() {
  if (link) console.log(JSON.stringify({ link, phones: phones.size, frame: current }));
}

function show(name) {
  current = name;
  report();
  for (const phone of phones) phone.write(`data: ${JSON.stringify({ frame: current })}\n\n`);
}

await mkdir(folder, { recursive: true });
await mkdir(frames, { recursive: true });
const tokenFile = join(folder, "token");
const token = await readFile(tokenFile, "utf8").catch(async () => {
  const fresh = randomBytes(24).toString("base64url");
  await writeFile(tokenFile, fresh, { mode: 0o600 });
  return fresh;
});
const base = `/session/${token.trim()}/`;
current = (await listFrames())[0];

const server = createServer(async (request, response) => {
  const url = new URL(request.url, "http://localhost");
  const reply = (status, type, body) =>
    response.writeHead(status, { "content-type": type, "cache-control": "no-store", "referrer-policy": "no-referrer" }).end(body);
  if (!url.pathname.startsWith(base)) return reply(404, "text/plain", "Not found");
  const route = `${request.method} ${url.pathname.slice(base.length)}`;
  if (route === "GET ") return reply(200, "text/html; charset=utf-8", page);
  if (route === "GET events") {
    response.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-store" });
    response.write(`data: ${JSON.stringify({ frame: current })}\n\n`);
    phones.add(response);
    report();
    return request.on("close", () => {
      phones.delete(response);
      report();
    });
  }
  const names = await listFrames();
  if (route === "GET frames") return reply(200, "application/json", JSON.stringify(names));
  const name = names.find((name) => name === url.searchParams.get("name"));
  if (route === "GET frame.png" && name) {
    const image = await readFile(join(frames, name)).catch(() => null);
    if (image) return reply(200, "image/png", image);
  }
  if (route === "POST show" && name) {
    show(name);
    return reply(204, "text/plain");
  }
  reply(404, "text/plain", "Not found");
});

server.on("error", (error) => {
  console.error(error.code === "EADDRINUSE" ? "Already running somewhere else. Stop that one first." : error.message);
  process.exit(1);
});
await new Promise((ready) => server.listen(PORT, ready));

const host = execFileSync("scutil", ["--get", "LocalHostName"], { encoding: "utf8" }).trim();
link = `http://${host}.local:${PORT}${base}`;
report();

for await (const name of createInterface({ input: process.stdin })) show(name);
process.exit();
