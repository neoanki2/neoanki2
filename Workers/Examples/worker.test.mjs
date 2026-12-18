import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import worker, { ExampleQuota } from "./worker.mjs";

const input = {
    expression: "draw", meaning: "attract attention", language: "en", count: 1,
    simpler: false, excluding: [], correctingInvalidOutput: false,
};
const example = { sentence: "The bright poster will draw attention.", meaning: "attract notice" };

function request(body, url = "https://examples.invalid/v1/examples") {
    return new Request(url, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
}

function bindings({ allowed = true, status = 204, completion } = {}) {
    const calls = [];
    return {
        calls,
        EXAMPLE_RATE_LIMIT: { limit: async () => ({ success: allowed }) },
        EXAMPLE_QUOTA: { idFromName: (name) => name, get: () => ({ fetch: async () => new Response(null, { status }) }) },
        AI: { run: async (...args) => {
            calls.push(args);
            return completion ?? { choices: [{ finish_reason: "stop", message: { content: JSON.stringify({ language: "en", examples: [example] }) } }] };
        } },
    };
}

test("passes only the permitted generation inputs to the fixed model", async () => {
    const env = bindings();
    const response = await worker.fetch(request(input), env);
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Cache-Control"), "no-store");
    assert.deepEqual(await response.json(), { language: "en", examples: [example] });
    const [[model, parameters]] = env.calls;
    assert.equal(model, "@cf/google/gemma-4-26b-a4b-it");
    assert.equal(parameters.max_completion_tokens, 96);
    assert.equal(parameters.store, false);
    assert.deepEqual(JSON.parse(parameters.messages[1].content), input);
});

test("rejects unexpected fields and oversized requests before inference", async () => {
    const env = bindings();
    assert.equal((await worker.fetch(request({ ...input, model: "another-model" }), env)).status, 400);
    assert.equal((await worker.fetch(request({ ...input, expression: "x".repeat(13_000) }), env)).status, 413);
    assert.equal((await worker.fetch(request(input, "http://examples.invalid/v1/examples"), env)).status, 404);
    assert.equal(env.calls.length, 0);
});

test("enforces both limits before consuming inference", async () => {
    for (const env of [bindings({ allowed: false }), bindings({ status: 429 })]) {
        assert.equal((await worker.fetch(request(input), env)).status, 429);
        assert.equal(env.calls.length, 0);
    }
});

test("rejects an incomplete upstream answer", async () => {
    const env = bindings({ completion: { choices: [{ finish_reason: "length", message: { content: "partial" } }] } });
    const response = await worker.fetch(request(input), env);
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: "invalid_completion" });
});

test("the quota caps calls atomically and resets the stored counter on a new UTC day", async () => {
    const sqlite = new DatabaseSync(":memory:");
    const sql = { exec(statement, ...values) {
        if (values.length === 0) return sqlite.exec(statement);
        return { toArray: () => sqlite.prepare(statement).all(...values) };
    } };
    const quota = new ExampleQuota({ storage: { sql } }, { REQUESTS_PER_DAY: "2" });
    const reserve = () => quota.fetch(new Request("https://quota.internal/", { method: "POST" })).status;
    assert.deepEqual([reserve(), reserve(), reserve()], [204, 204, 429]);
    sqlite.exec("UPDATE quota SET day = day - 1");
    assert.equal(reserve(), 204);
    assert.equal(sqlite.prepare("SELECT used FROM quota").get().used, 1);
    sqlite.close();
});
