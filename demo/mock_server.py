#!/usr/bin/env python3
"""Mock Loki + Prometheus for the t7y.nvim demo.

Serves made-up but plausible data for a small web shop ("api", "billing", "auth", "worker")
over the HTTP endpoints t7y uses:

  Loki        GET /loki/api/v1/query_range   (log queries + the count_over_time volume query)
  Prometheus  GET /api/v1/query_range, /api/v1/query

Only the LogQL/PromQL needed for the demo is understood: stream selectors, `|= "text"`,
`|~ "re"`, and `| field="value"` style filters on JSON fields. PromQL is routed by keyword.
About 40 minutes ago there is an incident: the payment provider times out and web-2 burns CPU.

    python3 demo/mock_server.py [port]      # default 3999
"""

import bisect
import json
import math
import random
import re
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 3999
NOW = time.time()
SPAN = 2 * 86400
INCIDENT = (NOW - 50 * 60, NOW - 34 * 60)
rng = random.Random(42)

HOSTS = {"api": ["web-1", "web-2"], "billing": ["web-2"], "auth": ["web-1"], "worker": ["jobs-1"]}
USERS = [f"u_{i:04d}" for i in rng.sample(range(10000), 40)]
ROUTES = [
    ("GET", "/api/products", 200, 35),
    ("GET", "/api/products/:id", 200, 22),
    ("GET", "/api/cart", 200, 18),
    ("POST", "/api/cart/items", 201, 41),
    ("GET", "/api/orders", 200, 63),
]
JOBS = ["send-order-email", "sync-inventory", "generate-invoice", "refresh-search-index"]
STACK = (
    "Error: Payment provider timeout after 10000ms\n"
    "    at PaymentClient.charge (src/billing/payment.client.ts:88:13)\n"
    "    at BillingService.chargeOrder (src/billing/billing.service.ts:142:24)\n"
    "    at CheckoutController.checkout (src/checkout/checkout.controller.ts:57:18)"
)

events = []  # (t, labels, line, fields)


def emit(t, service, level, context, message, **extra):
    host = rng.choice(HOSTS[service])
    ts = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + f".{int(t % 1 * 1000):03d}Z"
    obj = {"timestamp": ts, "level": level, "context": context, "message": message}
    obj.update(extra)
    labels = {"env": "prod", "service": service, "host": host}
    events.append((t, labels, json.dumps(obj, separators=(",", ":")), obj))


def checkout(t, incident):
    rid = str(uuid.UUID(int=rng.getrandbits(128)))[:18]
    user = rng.choice(USERS)
    order = f"ord_{rng.randint(100000, 999999)}"
    amount = round(rng.uniform(9, 240), 2)
    emit(t, "api", "info", "CheckoutController", "Checkout started", requestId=rid, userId=user, orderId=order)
    emit(t + 0.012, "billing", "info", "BillingService", "Charging card", requestId=rid, orderId=order, amount=amount, currency="EUR")
    if incident and rng.random() < 0.7:
        emit(t + 0.4, "billing", "warn", "PaymentClient", "Payment provider slow, retrying", requestId=rid, attempt=1, durationMs=5000)
        emit(t + 10.4, "billing", "error", "BillingService", "Payment provider timeout", requestId=rid, orderId=order, durationMs=10000, stack=STACK)
        emit(t + 10.41, "api", "error", "ExceptionsHandler", "POST /api/checkout 502", requestId=rid, status=502, durationMs=10412)
    else:
        d = rng.randint(180, 900)
        emit(t + d / 1000, "billing", "info", "BillingService", "Payment captured", requestId=rid, orderId=order, amount=amount, durationMs=d)
        emit(t + d / 1000 + 0.01, "api", "info", "HttpLogger", "POST /api/checkout 201", requestId=rid, status=201, durationMs=d + 15)
        emit(t + d / 1000 + 0.5, "worker", "info", "JobRunner", "Job queued", job="send-order-email", orderId=order)


def generate():
    t = NOW - SPAN
    while t < NOW:
        hour = time.localtime(t).tm_hour + time.localtime(t).tm_min / 60
        daily = 0.35 + 0.65 * max(0.0, math.sin((hour - 6) / 18 * math.pi))
        incident = INCIDENT[0] <= t <= INCIDENT[1]
        rate = daily * (2.6 if incident else 1.0)
        t += rng.expovariate(rate / 9.0)
        r = rng.random()
        if r < 0.45:
            method, path, status, base = rng.choice(ROUTES)
            d = max(3, int(rng.gauss(base, base / 3)))
            if rng.random() < 0.02:
                emit(t, "api", "warn", "Database", "Slow query", query="SELECT * FROM orders WHERE user_id = $1", durationMs=d * 40)
            emit(t, "api", "info", "HttpLogger", f"{method} {path} {status}", requestId=str(uuid.UUID(int=rng.getrandbits(128)))[:18], status=status, durationMs=d)
        elif r < 0.62:
            checkout(t, incident)
        elif r < 0.78:
            user = rng.choice(USERS)
            if rng.random() < 0.08:
                emit(t, "auth", "warn", "AuthService", "Invalid password", userId=user, attempts=rng.randint(2, 5))
            else:
                emit(t, "auth", "info", "AuthService", "User signed in", userId=user, method=rng.choice(["password", "google", "magic-link"]))
        else:
            job = rng.choice(JOBS)
            d = rng.randint(40, 4000)
            if rng.random() < 0.03:
                emit(t, "worker", "warn", "JobRunner", "Job failed, will retry", job=job, attempt=rng.randint(1, 3), durationMs=d)
            else:
                emit(t, "worker", "info", "JobRunner", "Job completed", job=job, durationMs=d)
    events.sort(key=lambda e: e[0])


generate()
TIMES = [e[0] for e in events]

# ─── LogQL (just enough) ──────────────────────────────────────────────────────

STR = r'"((?:[^"\\]|\\.)*)"'


def split_pipeline(s):
    parts, cur, quote = [], "", None
    for ch in s:
        if quote:
            cur += ch
            if ch == quote:
                quote = None
        elif ch in "\"`":
            quote = ch
            cur += ch
        elif ch == "|":
            parts.append(cur)
            cur = ""
        else:
            cur += ch
    parts.append(cur)
    return [p.strip() for p in parts if p.strip()]


def match_op(value, op, want):
    value = "" if value is None else str(value)
    if op in ("=", "=="):
        return value == want
    if op == "!=":
        return value != want
    if op == "=~":
        return re.fullmatch(want, value) is not None
    if op == "!~":
        return re.fullmatch(want, value) is None
    try:
        a, b = float(value), float(want)
    except ValueError:
        return False
    return {">": a > b, "<": a < b, ">=": a >= b, "<=": a <= b}[op]


def compile_logql(q):
    q = re.sub(r"(?m)#.*$", "", q).strip()
    m = re.match(r"\{([^}]*)\}", q)
    if not m:
        raise ValueError("parse error: queries must start with a {stream selector}")
    selectors = re.findall(r"(\w+)\s*(=~|!~|!=|=)\s*" + STR, m.group(1))
    line_filters, field_filters = [], []
    for stage in split_pipeline(q[m.end():]):
        if stage.startswith("="):
            line_filters.append(("contains", re.findall(STR, stage)[0]))
        elif stage.startswith("~"):
            line_filters.append(("regex", re.findall(STR, stage)[0]))
        else:
            fm = re.match(r"(\w+)\s*(=~|!~|!=|==|>=|<=|=|>|<)\s*(?:" + STR + r"|([\d.]+))\s*$", stage)
            if fm:
                field_filters.append((fm.group(1), fm.group(2), fm.group(3) if fm.group(3) is not None else fm.group(4)))

    def ok(ev):
        _, labels, line, obj = ev
        for k, op, v in selectors:
            if not match_op(labels.get(k), op, v):
                return False
        for kind, v in line_filters:
            if kind == "contains" and v not in line:
                return False
            if kind == "regex" and not re.search(v, line):
                return False
        for k, op, v in field_filters:
            val = obj.get(k, labels.get(k))
            if k == "detected_level":
                val = obj.get("level")
            if not match_op(val, op, v):
                return False
        return True

    return ok


def to_seconds(v):
    if v is None:
        return None
    try:
        x = float(v)
    except ValueError:
        return time.mktime(time.strptime(v[:19], "%Y-%m-%dT%H:%M:%S")) - time.timezone
    if x > 1e17:
        return x / 1e9
    if x > 1e14:
        return x / 1e6
    if x > 1e11:
        return x / 1e3
    return x


def step_seconds(v, default):
    if not v:
        return default
    m = re.fullmatch(r"([\d.]+)(ms|s|m|h)?", v)
    if not m:
        return default
    return float(m.group(1)) * {"ms": 0.001, "s": 1, "m": 60, "h": 3600, None: 1}[m.group(2)]


def loki_query_range(p):
    q = p.get("query", "")
    end = to_seconds(p.get("end")) or time.time()
    start = to_seconds(p.get("start")) or end - 3600
    if "count_over_time(" in q:
        inner = q.split("count_over_time(", 1)[1]
        window = step_seconds(re.findall(r"\[(\w+)\]", inner)[-1], 60)
        inner = inner[: inner.rfind("[")]
        ok = compile_logql(inner)
        step = step_seconds(p.get("step"), window)
        series = {}
        t = start
        while t <= end + 1e-6:
            lo, hi = bisect.bisect_right(TIMES, t - window), bisect.bisect_right(TIMES, t)
            counts = {}
            for ev in events[lo:hi]:
                if ok(ev):
                    lvl = ev[3].get("level", "unknown")
                    counts[lvl] = counts.get(lvl, 0) + 1
            for lvl, c in counts.items():
                series.setdefault(lvl, []).append([round(t, 3), str(c)])
            t += step
        result = [{"metric": {"detected_level": k}, "values": v} for k, v in sorted(series.items())]
        return {"status": "success", "data": {"resultType": "matrix", "result": result, "stats": {}}}
    ok = compile_logql(q)
    limit = int(p.get("limit", "100"))
    forward = p.get("direction", "backward").lower() == "forward"
    lo, hi = bisect.bisect_left(TIMES, start), bisect.bisect_left(TIMES, end)
    rng_ = range(lo, hi) if forward else range(hi - 1, lo - 1, -1)
    picked = []
    for i in rng_:
        if ok(events[i]):
            picked.append(events[i])
            if len(picked) >= limit:
                break
    streams = {}
    for t, labels, line, _ in picked:
        key = tuple(sorted(labels.items()))
        streams.setdefault(key, []).append([str(int(t * 1e9)), line])
    result = [{"stream": dict(k), "values": v} for k, v in streams.items()]
    return {"status": "success", "data": {"resultType": "streams", "result": result, "stats": {}}}


# ─── PromQL (routed by keyword) ───────────────────────────────────────────────


def noise(key, t, scale=1.0):
    r = random.Random(f"{key}:{int(t // 60)}")
    return (r.random() - 0.5) * 2 * scale


def in_incident(t):
    return INCIDENT[0] <= t <= INCIDENT[1]


def daily(t):
    lt = time.localtime(t)
    hour = lt.tm_hour + lt.tm_min / 60
    return 0.35 + 0.65 * max(0.0, math.sin((hour - 6) / 18 * math.pi))


HOSTS_ALL = ["web-1", "web-2", "jobs-1", "db-1"]
URLS = ["https://shop.example.com", "https://api.example.com/health", "https://admin.example.com", "https://status.example.com", "https://cdn.example.com/app.js"]


def prom_series(q):
    ql = q.lower()
    if "probe_success" in ql:
        return [({"url": u}, lambda t, u=u: 0.0 if u.startswith("https://status") and in_incident(t) else 1.0) for u in URLS]
    if "cert" in ql or "ssl" in ql:
        return [({"url": u}, lambda t, i=i: [83, 12, 47, 83, 5][i] - (NOW - t) / 86400) for i, u in enumerate(URLS)]
    if "probe_duration" in ql or "duration" in ql:
        return [({"url": u}, lambda t, u=u, i=i: max(0.02, 0.08 + 0.03 * i + noise(u, t, 0.02) + (1.9 if in_incident(t) and "api" in u else 0))) for i, u in enumerate(URLS)]
    if "memory" in ql or "mem" in ql:
        base = {"web-1": 0.46, "web-2": 0.52, "jobs-1": 0.31, "db-1": 0.71}
        return [({"host": h, "instance": f"{h}:9100"}, lambda t, h=h: min(0.98, base[h] + 0.08 * daily(t) + noise(h, t, 0.015) + (0.12 if h == "web-2" and in_incident(t) else 0))) for h in HOSTS_ALL]
    if "http_request" in ql or "rps" in ql:
        routes = ["/api/products", "/api/cart", "/api/checkout", "/api/orders"]
        return [({"route": r}, lambda t, r=r, i=i: max(0, (14 - 3 * i) * daily(t) + noise(r, t, 1.2))) for i, r in enumerate(routes)]
    if "cpu" in ql:
        base = {"web-1": 22, "web-2": 26, "jobs-1": 14, "db-1": 31}
        return [({"host": h, "instance": f"{h}:9100"}, lambda t, h=h: max(1, base[h] * (0.6 + 0.8 * daily(t)) + noise(h, t, 1.5) + (62 if h == "web-2" and in_incident(t) else 0))) for h in HOSTS_ALL]
    return [({"__name__": "up", "host": h, "instance": f"{h}:9100"}, lambda t: 1.0) for h in HOSTS_ALL]


def prom_query_range(p):
    start, end = to_seconds(p["start"]), to_seconds(p["end"])
    step = step_seconds(p.get("step"), 60)
    result = []
    for labels, f in prom_series(p.get("query", "")):
        values, t = [], start
        while t <= end + 1e-6:
            values.append([round(t, 3), f"{f(t):.6g}"])
            t += step
        result.append({"metric": labels, "values": values})
    return {"status": "success", "data": {"resultType": "matrix", "result": result}}


def prom_query(p):
    t = to_seconds(p.get("time")) or time.time()
    result = [{"metric": labels, "value": [t, f"{f(t):.6g}"]} for labels, f in prom_series(p.get("query", ""))]
    return {"status": "success", "data": {"resultType": "vector", "result": result}}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        u = urlparse(self.path)
        p = {k: v[0] for k, v in parse_qs(u.query).items()}
        routes = {
            "/loki/api/v1/query_range": loki_query_range,
            "/api/v1/query_range": prom_query_range,
            "/api/v1/query": prom_query,
        }
        fn = routes.get(u.path.rstrip("/"))
        if not fn:
            return self.reply(404, {"status": "error", "error": "not found: " + u.path})
        try:
            self.reply(200, fn(p))
        except Exception as e:  # noqa: BLE001 — surface parse errors like a real backend
            self.reply(400, {"status": "error", "errorType": "bad_data", "error": str(e)})

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    print(f"mock Loki + Prometheus on http://127.0.0.1:{PORT} ({len(events)} log lines)", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
