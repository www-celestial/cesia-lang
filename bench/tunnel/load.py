"""The visitors of relay.ce: connections that say nothing, then downloads on 1 and on 32 connections, then round trips of
one byte on one. One line of JSON. python3 -I load.py MODE RELAY-PORT RELAY-PID SECONDS IDLE"""
import json, os, selectors, socket, sys, time

mode, port, pid, seconds, idle = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4]), int(sys.argv[5])
tick = os.sysconf("SC_CLK_TCK")


def cpu():
    f = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    return (int(f[11]) + int(f[12])) / tick


def memory():
    return next(int(l.split()[1]) for l in open(f"/proc/{pid}/status") if l.startswith("VmRSS")) / 1024


def dial(first):
    s = socket.create_connection(("127.0.0.1", port))
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    s.settimeout(10)
    s.sendall(first)
    return s


def down(n):
    sel, room, total = selectors.DefaultSelector(), bytearray(1 << 20), 0
    opened = [dial(b"down 100000000000\n") for _ in range(n)]
    for s in opened:
        s.setblocking(False)
        sel.register(s, selectors.EVENT_READ)
    time.sleep(0.5)
    began, spent = time.time(), cpu()
    while time.time() - began < seconds:
        for key, _ in sel.select(0.1):
            total += key.fileobj.recv_into(room)
    took, spent = time.time() - began, cpu() - spent
    for s in opened:
        s.close()
    return total * 8 / took / 1e6, spent / (total / 1e9), spent / took


# The silent ones first: a relay that has worked keeps memory it would lend them.
rest = memory()
opened = []
for k in range(idle):
    s = dial(b"echo\n")
    assert s.recv(5) == b"ready"
    opened.append(s)
held = memory()
for s in opened:
    s.close()
time.sleep(1)
one = down(1)
time.sleep(0.3)
many = down(32)
time.sleep(0.5)
s = dial(b"echo\n")
assert s.recv(5) == b"ready"
times = []
until = time.time() + seconds / 2
while time.time() < until:
    t = time.perf_counter()
    s.sendall(b"p")
    s.recv(1)
    times.append((time.perf_counter() - t) * 1e6)
times.sort()
s.close()
time.sleep(0.5)
print(json.dumps({
    "Mode": mode, "Mbps1": round(one[0]), "Mbps32": round(many[0]), "CpuPerGB": round(many[1], 2), "Busy": round(many[2], 2),
    "P50us": round(times[len(times) // 2], 1), "P99us": round(times[len(times) * 99 // 100], 1), "RestMB": round(rest, 1),
    "IdleMB": round(held, 1), "KBPerConn": round((held - rest) * 1024 / max(1, idle), 1)}))
