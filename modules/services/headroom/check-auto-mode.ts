// Offline check that headroom passes Claude Code's auto mode safety check
// through: `safeguards` goes upstream, `safeguard_results` comes back in
// `message_delta`, including on the buffered CCR path (broken before 0.40).
// Also covers a server-side `headroom_retrieve` round trip, and that headroom
// starts at all with the module's real unit environment (bind host included).
// Run with `just check-headroom-auto-mode [version]`; no API calls are made.
// Lives beside the module, not in bun-scripts: repo-only, never installed.
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const pinned = readFileSync(
  join(import.meta.dir, "_package.nix"),
  "utf8",
).match(/version = "([^"]+)"/)![1];
const version = process.argv[2] || pinned;
// The unit's `Environment=` list, evaluated from the host config by the recipe.
if (!process.env.HEADROOM_UNIT_ENV)
  throw new Error("HEADROOM_UNIT_ENV unset: run via just");
const unitEnv = Object.fromEntries(
  (JSON.parse(process.env.HEADROOM_UNIT_ENV) as string[]).map((e) => {
    const i = e.indexOf("=");
    return [e.slice(0, i), e.slice(i + 1)];
  }),
);
const BETA = "dangerous-tool-use-2026-09-03";
const verdicts = { status: "checked" };

let forwarded = true;
let buffered = 0;
let retrieveAsked = false;
let retrieved = false;
const upstream = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  async fetch(req) {
    if (new URL(req.url).pathname !== "/v1/messages") return Response.json({});
    const body: any = await req.json();
    const asked =
      "safeguards" in body &&
      !!req.headers.get("anthropic-beta")?.includes(BETA);
    forwarded &&= asked;
    const results = asked ? { safeguard_results: verdicts } : {};
    const message = {
      id: "msg_1",
      type: "message",
      role: "assistant",
      model: body.model,
      content: [],
      stop_reason: null,
      stop_sequence: null,
      usage: { input_tokens: 1, output_tokens: 1 },
    };
    if (!body.stream) {
      buffered++;
      // Play a model that expands a compression marker once.
      const sent = JSON.stringify(body.messages);
      retrieved ||= sent.includes('"tool_use_id":"toolu_retrieve"');
      const hash = sent.match(/hash=([a-f0-9]{12,})/)?.[1];
      if (hash && !retrieveAsked) {
        retrieveAsked = true;
        return Response.json({
          ...message,
          content: [
            {
              type: "tool_use",
              id: "toolu_retrieve",
              name: "headroom_retrieve",
              input: { hash },
            },
          ],
          stop_reason: "tool_use",
          ...results,
        });
      }
      return Response.json({
        ...message,
        content: [{ type: "text", text: "ok" }],
        stop_reason: "end_turn",
        ...results,
      });
    }
    const events = [
      { type: "message_start", message },
      {
        type: "content_block_start",
        index: 0,
        content_block: { type: "text", text: "" },
      },
      {
        type: "content_block_delta",
        index: 0,
        delta: { type: "text_delta", text: "ok" },
      },
      { type: "content_block_stop", index: 0 },
      {
        type: "message_delta",
        delta: { stop_reason: "end_turn", ...results },
        usage: { output_tokens: 1 },
      },
      { type: "message_stop" },
    ];
    return new Response(
      events
        .map((e) => `event: ${e.type}\ndata: ${JSON.stringify(e)}\n\n`)
        .join(""),
      { headers: { "content-type": "text/event-stream" } },
    );
  },
});

const probe = Bun.serve({ port: 0, fetch: () => new Response() });
const port = probe.port;
probe.stop(true);
const home = mkdtempSync(join(tmpdir(), "headroom-check-"));
const proxy = Bun.spawn(
  ["uvx", "--from", `headroom-ai[proxy,code]==${version}`, "headroom", "proxy"],
  {
    env: {
      ...process.env,
      ...unitEnv,
      // Own workspace so the live proxy's state is untouched.
      HOME: home,
      HEADROOM_WORKSPACE_DIR: join(home, ".headroom"),
      UV_CACHE_DIR: process.env.UV_CACHE_DIR ?? `${process.env.HOME}/.cache/uv`,
      HEADROOM_PORT: String(port),
      ANTHROPIC_TARGET_API_URL: `http://127.0.0.1:${upstream.port}`,
    },
    stdout: "ignore",
    stderr: "pipe",
  },
);

// Repetitive build log: compresses lossily, leaving a CCR retrieve marker.
const log = Array.from(
  { length: 600 },
  (_, i) =>
    `[build] 10:${String(i % 60).padStart(2, "0")} DEBUG compiling src/widget_${i}.ts -> dist/widget_${i}.js ok` +
    (i % 97 === 0 ? `\nERROR widget_${i}: type mismatch` : ""),
).join("\n");

const messages: unknown[] = [{ role: "user", content: "build it" }];
const turn = (id: string, output: string) =>
  messages.push(
    {
      role: "assistant",
      content: [
        { type: "tool_use", id, name: "Bash", input: { command: "build" } },
      ],
    },
    {
      role: "user",
      content: [{ type: "tool_result", tool_use_id: id, content: output }],
    },
  );

const stderr = new Response(proxy.stderr).text();

let failure = "";
try {
  const base = `http://127.0.0.1:${port}`;
  for (let i = 0; ; i++) {
    if ((await fetch(`${base}/health`).catch(() => null))?.ok) break;
    if (i > 150 || proxy.exitCode !== null) {
      proxy.kill();
      throw new Error(
        `headroom did not start:\n${(await stderr).slice(-1500)}`,
      );
    }
    await Bun.sleep(2000);
  }
  for (const [i, output] of [log, "ok", "ok"].entries()) {
    turn(`toolu_${i}`, output);
    const res = await fetch(`${base}/v1/messages?beta=true`, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-api-key": "fake",
        "anthropic-version": "2023-06-01",
        "anthropic-beta": `claude-code-20250219,${BETA}`,
        "user-agent": "claude-cli/2.1.358 (external, cli)",
      },
      body: JSON.stringify({
        model: "claude-sonnet-5-6",
        max_tokens: 1000,
        stream: true,
        safeguards: [{ type: "dangerous_tool_use" }],
        tools: [
          {
            name: "Bash",
            description: "Run a command",
            input_schema: { type: "object", properties: {} },
          },
        ],
        messages,
      }),
    });
    const delta = (await res.text())
      .split("\n")
      .filter((l) => l.startsWith("data:"))
      .map((l) => JSON.parse(l.slice(5)))
      .find((e) => e.type === "message_delta");
    if (!delta?.delta?.safeguard_results)
      failure ||= `request ${i + 1}: no safeguard_results in message_delta`;
  }
  if (!forwarded)
    failure ||= "safeguards field or beta header not sent upstream";
  if (!buffered) failure ||= "buffered CCR path not exercised";
  if (!retrieved) failure ||= "headroom_retrieve round trip not exercised";
} finally {
  proxy.kill();
  await proxy.exited;
  upstream.stop(true);
  rmSync(home, { recursive: true, force: true });
}

console.log(
  `headroom ${version}: ${failure ? `FAIL (${failure})` : "OK"}, ${buffered} buffered request(s), bind ${unitEnv.HEADROOM_HOST}`,
);
process.exit(failure ? 1 : 0);
