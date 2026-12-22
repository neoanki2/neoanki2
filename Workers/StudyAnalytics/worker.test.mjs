import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import worker, { StudyCounts } from "./worker.mjs";

const today = Math.floor(Date.now() / 86_400_000);
const first = "d1aa6676-7cae-4e16-9952-a4d87c744501";
const second = "5d3ecd96-69b5-4588-bc06-4946186e6222";
const token = "a".repeat(64);

function fixture(t) {
    const db = new DatabaseSync(":memory:");
    t.after(() => db.close());
    const sql = {
        exec(query, ...args) {
            const rows = db.prepare(query).all(...args);
            return { one: () => rows[0] };
        },
    };
    const storage = new StudyCounts({ storage: { sql } });
    const env = {
        STUDY_COUNTS: { idFromName: (name) => name, get: () => ({
            fetch: (url, init) => storage.fetch(new Request(url, init)),
        }) },
        STUDY_RATE_LIMIT: { limit: async () => ({ success: true }) },
        STUDY_REPORT_TOKEN: token,
    };
    const send = (path, init) => worker.fetch(new Request("https://reports.example" + path, init), env);
    const record = (installationID, ...days) => send("/v1/study-counts", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ installationID, days }),
    });
    const summary = async (days) => {
        const response = await send("/v1/summary?days=" + days, { headers: { Authorization: "Bearer " + token } });
        assert.equal(response.status, 200);
        const { activeStudyInstallations, cardReviews } = await response.json();
        return [activeStudyInstallations, cardReviews];
    };
    return { db, env, send, record, summary };
}

test("summary deduplicates installations across dates and repeated or older uploads", async (t) => {
    const { record, summary } = fixture(t);
    const totals = [{ day: today - 1, reviews: 7 }, { day: today, reviews: 3 }];
    assert.equal((await record(first, ...totals)).status, 204);
    assert.equal((await record(first.toUpperCase(), ...totals)).status, 204);
    assert.equal((await record(first, { day: today, reviews: 2 })).status, 204);
    assert.equal((await record(first, { day: today, reviews: 4 })).status, 204);
    assert.equal((await record(second, { day: today, reviews: 5 })).status, 204);
    assert.deepEqual(await summary(7), [2, 16]);
    assert.deepEqual(await summary(1), [2, 9]);
});

test("collector bounds inputs and protects aggregate reports", async (t) => {
    const { env, send, record, summary } = fixture(t);
    assert.equal((await send("/v1/summary")).status, 401);
    assert.equal((await send("/v1/summary?days=91", { headers: { Authorization: "Bearer " + token } })).status, 400);
    assert.equal((await record("not-an-installation-id", { day: today, reviews: 1 })).status, 400);
    assert.equal((await record(first, { day: today, reviews: 1, front: "private" })).status, 400);
    assert.equal((await record(first, { day: today, reviews: 0 })).status, 400);
    assert.equal((await record(first, { day: today, reviews: 1.5 })).status, 400);
    assert.equal((await record(first, { day: today + 2, reviews: 1 })).status, 400);
    assert.equal((await send("/v1/study-counts", {
        method: "POST", headers: { "Content-Type": "application/json" }, body: " ".repeat(8193),
    })).status, 413);
    env.STUDY_RATE_LIMIT.limit = async () => ({ success: false });
    assert.equal((await record(first, { day: today, reviews: 1 })).status, 429);
    assert.deepEqual(await summary(30), [0, 0]);
});

test("old uploads cannot restore expired rows and the retention job removes stored rows", async (t) => {
    const { db, env, record, summary } = fixture(t);
    db.prepare("INSERT INTO study_day VALUES (?, ?, ?)").run(today - 90, first, 11);
    await worker.scheduled({}, env);
    assert.equal(db.prepare("SELECT COUNT(*) AS count FROM study_day").get().count, 0);
    assert.equal((await record(first, { day: today - 90, reviews: 6 })).status, 204);
    assert.equal((await record(first, { day: today - 89, reviews: 7 })).status, 204);
    assert.deepEqual(await summary(90), [1, 7]);
    assert.equal(db.prepare("SELECT COUNT(*) AS count FROM study_day").get().count, 1);
});
