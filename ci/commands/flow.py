"""Loopback TLS relay and independent observer for the two command programs."""
import argparse
import base64
import contextlib
import http.client
import http.server
import itertools
import json
import os
import select
import struct
from pathlib import Path
import shutil
import ssl
import subprocess
import tempfile
import threading
import time

launcher = os.environ.get("HIRSEL", "hirsel")


def command(place, args):
    host = [launcher, "launcher", "run", "./app", "--"] if place.name == "producer" else ["./app"]
    return [*host, *map(str, args)]


def run(place, *args):
    return subprocess.check_output(command(place, args), cwd=place, text=True).strip()


def stop(child):
    if child.poll() is None:
        pid = child.pid
        if not (Path(f"/proc/{pid}/exe").samefile(child.image)):
            owned = Path(f"/proc/{pid}/task/{pid}/children").read_text().split()
            pid, = [int(p) for p in owned if Path(f"/proc/{p}/exe").samefile(child.image)]
        comm = subprocess.check_output(["ps", "-o", "comm=", "-p", str(pid)], text=True).strip()
        assert comm == "app" and Path(f"/proc/{pid}/exe").samefile(child.image)
        os.kill(pid, 9)
    child.wait()


@contextlib.contextmanager
def process(place, *args):
    child = subprocess.Popen(command(place, args), cwd=place, stdout=subprocess.PIPE, text=True)
    child.image = place / "app"
    try:
        yield child
    finally:
        stop(child)


trace = []
probe_keys = itertools.count(1)
ready, signal = os.pipe()
release = threading.Event()


def forward(port, path, body, headers):
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port)) as conn:
        conn.request("POST", path, body, headers)
        reply = conn.getresponse()
        return reply.status, reply.read()


class Relay(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        headers = {k: self.headers[k] for k in ("Idempotency-Key", "Authorization", "Content-Type")}
        start = time.monotonic_ns()
        if self.server.before and self.server.cut == len(trace) + 1:
            status, reply = 0, b""
        else:
            status, reply = forward(self.server.port, self.path, body, headers)
        trace.append((self.path, body, headers, status, reply, time.monotonic_ns() - start))
        if self.server.cut == len(trace):
            self.server.cut = 0
            os.write(signal, b"!")
            release.wait()
            return
        self.send_response(status)
        self.send_header("Content-Length", str(len(reply)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(reply)


@contextlib.contextmanager
def relay():
    with http.server.HTTPServer(("127.0.0.1", 0), Relay) as server:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(root / "server.pem", root / "server.key")
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        server.cut = 0
        server.before = False
        server.url = f"https://localhost:{server.server_port}"
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            yield server
        finally:
            release.set()
            server.shutdown()
            thread.join()


def serve(server, count):
    run(producer, "serve", count, server.url)


def inspect(place):
    return run(place, "inspect").split()


def provision():
    run(producer, "init")
    run(receiver, "init")
    shutil.copy(root / "ca.pem", producer)
    shutil.copy(producer / "writer", receiver)
    for name in ("receiver", "pins"):
        shutil.copy(receiver / name, producer)
    trace.clear()
    release.clear()


def unpack(body):
    return base64.b64decode(json.loads(body)["data"], validate=True)


def packet(raw):
    return json.dumps({"data": base64.b64encode(raw).decode()}, separators=(",", ":")).encode()


def probe(server, event, expected, mutate=lambda raw: raw, path="/lookup", reuse=False):
    _, body, headers, _, reply, _ = event
    request = mutate(unpack(body))
    if not reuse:
        headers = {**headers, "Idempotency-Key": f'"{next(probe_keys):032x}"'}
    status, answer = forward(server.port, path, packet(request), headers)
    if isinstance(expected, int):
        assert status == expected, (path, status, expected)
        if status == 422:
            assert json.loads(answer) == {"refused": "request_mismatch"}
        return
    assert status == 200 and unpack(answer).startswith(request), (status, answer)
    if expected == "same":
        assert answer == reply
    else:
        suffix = unpack(answer)[len(request):]
        assert suffix == struct.pack("<II", 1, {"changed": 3, "gap": 2, "expired": 4}[expected]), suffix


def next_number(raw, number):
    at = raw.index(b"lookup") + len(b"lookup")
    assert struct.unpack_from("<Q", raw, at) == (1,)
    return raw[:at] + struct.pack("<Q", number) + raw[at + 8:]


def change_digit(raw):
    assert struct.unpack_from("<Q", raw, len(raw) - 8) == (3,)
    return raw[:-8] + struct.pack("<Q", 7)


def conflicts(server, event, saved):
    path, body, headers, _, reply, _ = event
    for reason in ("changed", "gap", "transport"):
        with process(receiver, "active") as sink:
            server.port = int(sink.stdout.readline())
            if reason == "transport":
                key = {**headers, "Idempotency-Key": f'"{next(probe_keys):032x}"'}
                assert forward(server.port, path, body, key) == (200, reply)
                probe(server, (path, body, key, 200, reply, 0), 422, change_digit, path, True)
            elif reason == "gap":
                probe(server, event, 409, lambda raw: next_number(raw, 3), path)
            else:
                probe(server, event, 409, change_digit, path)
            probe(server, event, "same")
        assert inspect(receiver)[:4] == saved[:4], reason
        print("verified", reason, "422" if reason == "transport" else "409", "unchanged receipt and effects")


def check_receipt(server, event):
    raw = unpack(event[1])
    assert raw.count(b"checkout") == 1
    writer = (producer / "writer").read_bytes()
    target = (producer / "receiver").read_bytes()
    assert writer in raw and target in raw and writer != target
    for path in ("/receive", "/lookup"):
        probe(server, event, 401, lambda b: b.replace(b"checkout", b"stranger"), path, True)
        probe(server, event, 401, lambda b: b.replace(b"ledger", b"second"), path)
        probe(server, event, 401, lambda b: b.replace(writer, target), path)
        probe(server, event, 401, lambda b: b.replace(target, writer), path)
        if path == "/lookup":
            probe(server, event, "gap", lambda b: next_number(b, 3), path)
            probe(server, event, "changed", change_digit, path)
    probe(server, event, "same")


def journal(place):
    end = max(place.glob("j-*.end"), key=lambda f: int(f.stem[2:]))
    return end.name, end.read_bytes(), end.with_suffix("").read_bytes()


def tear(place, position, check):
    # Simulate lost END and incomplete final frames on isolated, never-served copies.
    name, end, data = journal(place)
    assert data[16:24] == b"HIRSTORE"
    offset = 72
    cuts = []
    while offset < len(data):
        size, = struct.unpack_from("<I", data, offset + 4)
        limit = offset + 16 + size
        assert limit <= len(data)
        cuts.append((offset, limit))
        offset = limit
    start, limit = cuts[position]
    for cut in (start, (start + limit) // 2, limit - 1):
        with tempfile.TemporaryDirectory(dir=root) as work:
            copy = Path(work) / place.name
            shutil.copytree(place, copy, ignore=shutil.ignore_patterns("app"))
            os.link(place / "app", copy / "app")
            (copy / name).write_bytes(end[:72])
            (copy / name).with_suffix("").write_bytes(data[:cut])
            check(inspect(copy))
    print("verified three cuts at frame", position, place.name, len(cuts), "frames")


def interrupt(server, number, before=False):
    release.clear()
    server.before = before
    server.cut = number
    with process(receiver, "active") as sink:
        server.port = int(sink.stdout.readline())
        print("serving", server.port, flush=True)
        with process(producer, "serve", 8, server.url) as source:
            pidfd = os.pidfd_open(source.pid)
            try:
                done, _, _ = select.select([ready, pidfd], [], [])
                if ready not in done:
                    raise RuntimeError(f"producer stopped before first receipt ({source.wait()})")
                os.read(ready, 1)
            finally:
                os.close(pidfd)
            assert len(trace) == number and trace[-1][3] == (0 if before else 200), trace[-1][3:]
            stop(source)
            stop(sink)
            release.set()


def flow(server):
    run(producer, "submit")
    run(producer, "submit")
    run(producer, "change")
    run(producer, "queue")

    before = inspect(producer)
    assert before[:7] == "1 0 0 0 0 0 6".split(), before
    interrupt(server, 1)

    def before_receipt(state):
        assert state[:3] == ["0", "0", "0"], state

    def before_reply(state):
        assert state[:7] == "1 0 0 0 0 0 6".split(), state

    tear(receiver, -1, before_receipt)
    tear(producer, -1, before_reply)
    assert "uncertain" in inspect(producer)
    saved = inspect(receiver)
    print("first receipt", saved)
    assert saved[:3] == ["3", "0", "0"]
    with process(receiver, "wrong") as sink:
        server.port = int(sink.stdout.readline())
        for path in ("/receive", "/lookup"):
            probe(server, trace[0], 401, path=path, reuse=True)
    assert inspect(receiver)[:4] == saved[:4]
    print("verified denied issuer 401 on both routes, unchanged receipt and effects")
    conflicts(server, trace[0], saved)
    run(producer, "fail", 2)
    with process(receiver, "retire") as sink:
        server.port = int(sink.stdout.readline())
        print("serving", server.port, flush=True)
        serve(server, 1)
        assert trace[1][0] == "/lookup" and trace[0][1] == trace[1][1] and trace[1][4] == trace[0][4]
        assert "callback" in inspect(producer)
        check_receipt(server, trace[0])
    assert inspect(receiver)[:4] == saved[:4]
    print("verified route and Store identity denials 401 on both routes, unchanged receipt and effects")
    with process(receiver, "retire") as sink:
        server.port = int(sink.stdout.readline())
        run(producer, "fail", 1)
        run(producer, "retry", 1)
        serve(server, 1)
        assert inspect(producer)[1] == "0" and len(trace) == 2
        run(producer, "fail", 0)
        run(producer, "retry", 1)
        serve(server, 6)
        result = inspect(producer)
        assert result[:9] == "1 6 314 10 1 1 0 0 2".split() and "offline" in result, result
        print("settled", result)
        assert len(trace) == 7
        probe(server, trace[0], "expired")
        probe(server, trace[-1], "same")
        probe(server, trace[-1], "same", path="/receive")
    assert inspect(receiver)[:3] == ["314", "1", "0"]


def ticket(event):
    raw = unpack(event[1])
    return struct.unpack_from("<Q", raw, raw.index(b"lookup") + 6)[0]


def before_delivery(server):
    run(producer, "submit")
    interrupt(server, 1, before=True)
    assert inspect(receiver)[:3] == ["0", "0", "0"]
    assert "uncertain" in inspect(producer)
    interrupt(server, 3)
    assert [row[0] for row in trace] == ["/receive", "/lookup", "/receive"]
    assert trace[0][1:3] == trace[2][1:3]
    assert inspect(receiver)[:3] == ["3", "0", "0"]
    with process(receiver, "gone") as sink:
        server.port = int(sink.stdout.readline())
        serve(server, 1)
        assert "interrupted" in inspect(producer) and len(trace) == 3
        run(producer, "retry", 1)
        serve(server, 1)
        assert len(trace) == 4 and trace[-1][0] == "/lookup" and trace[-1][4] == trace[2][4]
        assert inspect(producer)[:3] == ["1", "1", "3"]
    assert inspect(receiver)[:3] == ["3", "0", "0"]


def expired_keys():
    # Advance beyond the 1500 ms transport retention on a disconnected copy.
    with tempfile.TemporaryDirectory(dir=root) as work:
        copy = Path(work) / "receiver"
        shutil.copytree(receiver, copy, ignore=shutil.ignore_patterns("app"))
        os.link(receiver / "app", copy / "app")
        time.sleep(1.6)
        deleted, before, after = map(int, run(copy, "expired").split())
        assert 0 < deleted <= 256 and after < before
        print("expired keys", deleted, "logical bytes", before, after, "files", disk(copy))
        return after


def refusal(server):
    run(producer, "submit")
    first = int(inspect(producer)[6])
    run(producer, "decline")
    second = int(inspect(producer)[6])
    interrupt(server, 2)
    assert [ticket(event) for event in trace] == [1, 2]

    def before_fold(state):
        assert state[:7] == "1 0 0 0 0 0 2".split() and "uncertain" in state, state
        assert any(item.startswith("store.triggers.pending=1/") for item in state), state

    def after_fold(state):
        assert state[:7] == "1 1 3 0 0 0 1".split() and "uncertain" not in state, state
        assert any(item.startswith("store.triggers.pending=1/") for item in state), state

    def before_refusal(state):
        assert state[:3] == ["3", "0", "0"], state
        assert "version=6" in state, state

    # Last three producer commits are settlement with successor, start, dispatch.
    tear(producer, -3, before_fold)
    tear(producer, -2, after_fold)
    tear(producer, -1, after_fold)
    tear(receiver, -1, before_refusal)
    first_state = inspect(producer)
    assert first_state[:4] == ["1", "1", "3", "0"] and "uncertain" in first_state
    saved = inspect(receiver)
    assert saved[:3] == ["3", "0", "0"] and "version=7" in saved, saved
    expired_keys()
    with process(receiver, "gone") as sink:
        server.port = int(sink.stdout.readline())
        serve(server, 1)
        assert len(trace) == 3 and trace[2][0] == "/lookup" and trace[1][4] == trace[2][4]
    final = inspect(producer)
    assert final[:4] == ["1", "2", "3", "10"]
    assert inspect(receiver)[:3] == ["3", "0", "0"]
    observed = [first, second]
    for event, total in zip(trace[:2], (first_state[2], final[3])):
        reply = unpack(event[4])
        tag, outcome = struct.unpack_from("<IQ", reply, len(reply) - 12)
        assert tag == ticket(event) - 1 and outcome == int(total)
        observed.extend((ticket(event), outcome, int(total)))
    print("observed", observed)
    (root / "observed").write_bytes(bytes(observed))


def negative(server, mode, action, reason):
    run(producer, action, 1)
    run(producer, "batch", 1)
    with process(receiver, mode) as sink:
        server.port = int(sink.stdout.readline())
        serve(server, 1)
        result = inspect(producer)
        assert result[1] == "0" and result[6] == "2" and reason in result, result
        assert len(trace) == 1
    assert inspect(receiver)[:3] == ["0", "0", "0"]


def disk(place):
    return sum(f.stat().st_size for f in place.glob("*") if f.name.startswith(("j-", "p-", "MANIFEST")))


def pressure(server):
    settled = []
    samples = []
    for batch in range(10):
        run(producer, "batch", 8)
        before = inspect(producer)
        assert before[6] == "8" and 0 < int(before[7]) <= 32768, before
        with process(receiver, "active") as sink:
            server.port = int(sink.stdout.readline())
            serve(server, 8)
        a, b = inspect(producer), inspect(receiver)
        assert a[6:9] == ["0", "0", "2"] and a[1] == a[4] == b[1] == str(8 * (batch + 1))
        samples.append((before[7], a[9:11], b[3]))
        if batch in (0, 9):
            print("served", b[1], "live charges and row bytes", samples[-1],
                  "store files", disk(producer), disk(receiver), a, b)
            settled.append(expired_keys())
        assert "store.triggers.pending=0/0" in a and "store.triggers.outcomes=0/0" in a
        assert "store.triggers.ready=0/0" in a and "due=0/0" in a
        assert all("steps" not in name and "caps" not in name for name in a)
    assert settled[0] == settled[-1], settled
    assert len(trace) == 80 and all(sample == samples[0] for sample in samples)


def scenario(test, *args):
    global producer, receiver
    with tempfile.TemporaryDirectory(dir=root) as work:
        producer, receiver = Path(work) / "producer", Path(work) / "receiver"
        for place in (producer, receiver):
            place.mkdir()
            os.link(root / place.name / "app", place / "app")
        provision()
        with relay() as proxy:
            test(proxy, *args)
        print("passed", test.__name__, *args, len(trace), "requests")


cases = {
    "flow": (flow,),
    "before_delivery": (before_delivery,),
    "refusal": (refusal,),
    "swap": (negative, "swap", "submit", "unsupported"),
    "gone": (negative, "gone", "submit", "unsupported"),
    "oversize": (negative, "active", "oversize", "size"),
    "refusing": (negative, "active", "refusing", "size"),
    "pressure": (pressure,),
}
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("work", type=Path)
parser.add_argument("--case", choices=cases)
args = parser.parse_args()
root = args.work.resolve()
for case in ([args.case] if args.case else cases):
    scenario(*cases[case])
