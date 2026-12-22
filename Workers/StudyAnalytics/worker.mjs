import { timingSafeEqual } from "node:crypto";

const millisecondsPerDay = 86_400_000;
const retainedDays = 90;
const maxBodyBytes = 8_192;
const maxDailyReviews = 100_000;
const installationIDPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const headers = { "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" };
const utcDay = () => Math.floor(Date.now() / millisecondsPerDay);
const isoDate = (day) => new Date(day * millisecondsPerDay).toISOString().slice(0, 10);
const status = (code) => new Response(null, { status: code, headers });

function studyCounts(env) {
    return env.STUDY_COUNTS.get(env.STUDY_COUNTS.idFromName("study-counts"));
}

export default {
    async fetch(request, env) {
        const url = new URL(request.url);
        if (url.protocol !== "https:") return status(404);
        try {
            if (url.pathname === "/v1/study-counts" && !url.search) {
                if (request.method !== "POST") return status(405);
                if (!/^application\/json(?:\s*;|$)/i.test(request.headers.get("Content-Type") ?? "")) return status(415);
                if (Number(request.headers.get("Content-Length")) > maxBodyBytes) return status(413);
                const limit = await env.STUDY_RATE_LIMIT.limit({ key: request.headers.get("CF-Connecting-IP") ?? "unknown" });
                if (!limit.success) return status(429);

                const body = await readBody(request);
                if (body === undefined) return status(413);
                let input;
                try { input = JSON.parse(body); }
                catch { return status(400); }
                if (!validReport(input)) return status(400);

                return await studyCounts(env).fetch("https://counts.internal/record", {
                    method: "POST",
                    body: JSON.stringify({ installationID: input.installationID.toLowerCase(), days: input.days }),
                });
            }

            if (url.pathname === "/v1/summary") {
                if (request.method !== "GET") return status(405);
                if (!authorized(request, env.STUDY_REPORT_TOKEN)) return status(401);
                const days = url.searchParams.get("days") ?? "30";
                if (!/^[1-9][0-9]?$/.test(days) || Number(days) > retainedDays) return status(400);
                return await studyCounts(env).fetch("https://counts.internal/summary?days=" + days);
            }

            return status(404);
        } catch {
            return status(503);
        }
    },

    async scheduled(_event, env) {
        const response = await studyCounts(env).fetch("https://counts.internal/prune", { method: "POST" });
        if (response.status !== 204) throw new Error("Study analytics retention cleanup failed");
    },
};

function authorized(request, token) {
    // The operator generates 32 random bytes encoded as lowercase hex. The token stays out of app builds.
    if (typeof token !== "string" || !/^[0-9a-f]{64}$/.test(token)) return false;
    const supplied = request.headers.get("Authorization");
    if (supplied?.length !== 71 || !/^Bearer [0-9a-f]{64}$/.test(supplied)) return false;
    const encode = new TextEncoder();
    return timingSafeEqual(encode.encode(supplied.slice(7)), encode.encode(token));
}

async function readBody(request) {
    if (!request.body) return "";
    const reader = request.body.getReader();
    const buffer = new Uint8Array(maxBodyBytes);
    let offset = 0;
    try {
        for (;;) {
            const { value, done } = await reader.read();
            if (done) return new TextDecoder().decode(buffer.subarray(0, offset));
            if (offset + value.length > maxBodyBytes) {
                await reader.cancel();
                return undefined;
            }
            buffer.set(value, offset);
            offset += value.length;
        }
    } finally {
        reader.releaseLock();
    }
}

function validReport(input) {
    return input && Object.keys(input).length === 2
        && typeof input.installationID === "string" && installationIDPattern.test(input.installationID)
        && Array.isArray(input.days) && input.days.length >= 1 && input.days.length <= retainedDays
        && input.days.every((row) => row && Object.keys(row).length === 2
            && Number.isInteger(row.day) && row.day >= 0 && row.day <= utcDay() + 1
            && Number.isInteger(row.reviews) && row.reviews >= 1 && row.reviews <= maxDailyReviews)
        && new Set(input.days.map((row) => row.day)).size === input.days.length;
}

export class StudyCounts {
    constructor(state) {
        this.sql = state.storage.sql;
        this.sql.exec(`
            CREATE TABLE IF NOT EXISTS study_day (
                day INTEGER NOT NULL,
                installation_id TEXT NOT NULL,
                reviews INTEGER NOT NULL,
                PRIMARY KEY (day, installation_id)
            ) WITHOUT ROWID
        `);
    }

    async fetch(request) {
        const url = new URL(request.url);
        const today = utcDay();
        const oldest = today - retainedDays + 1;
        switch (url.pathname) {
        case "/record": {
            const { installationID, days } = await request.json();
            this.sql.exec(`
                INSERT INTO study_day (day, installation_id, reviews)
                SELECT value ->> 'day', ?, value ->> 'reviews'
                FROM json_each(?) WHERE value ->> 'day' >= ?
                ON CONFLICT(day, installation_id) DO UPDATE SET reviews = excluded.reviews
                WHERE excluded.reviews > study_day.reviews
            `, installationID, JSON.stringify(days), oldest);
            return status(204);
        }
        case "/summary": {
            const first = today - Number(url.searchParams.get("days")) + 1;
            const totals = this.sql.exec(`
                SELECT COUNT(DISTINCT installation_id) AS activeStudyInstallations,
                    COALESCE(SUM(reviews), 0) AS cardReviews
                FROM study_day WHERE day BETWEEN ? AND ?
            `, first, today).one();
            return Response.json({ fromUTC: isoDate(first), throughUTC: isoDate(today), ...totals }, { headers });
        }
        case "/prune":
            this.sql.exec("DELETE FROM study_day WHERE day < ?", oldest);
            return status(204);
        default:
            return status(404);
        }
    }
}
