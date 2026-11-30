#!/usr/bin/env python3
"""Marvel Manager laptop probe – find out how the Axpert inverter's WiFi
module (EyBond, network "E5000…") or USB port can be talked to locally.

Python 3.8+, standard library only. Run from a laptop joined to the
inverter's WiFi (or with a USB cable for the `usb` command).

  python marvel_probe.py scan                 # full TCP port scan of the module
  python marvel_probe.py eybond               # connect-back test, several variants
  python marvel_probe.py listen               # announce, then just record what the module sends
  python marvel_probe.py usb /dev/hidraw0     # Linux: talk PI30 over the inverter's USB port

Windows: run in PowerShell / Command Prompt with  py marvel_probe.py eybond
When Windows Firewall asks about Python, tick BOTH "Private" and "Public"
(the inverter hotspot is a Public network) – otherwise the module cannot
connect back. USB on Windows: use Voltronic's WatchPower PC software.

Every run writes a log file (marvel_probe_<time>.log) next to the script;
paste it back into the chat.
"""
import argparse
import asyncio
import datetime as dt
import os
import socket
import struct
import sys
import time

UDP_PORT = 58899
TCP_PORT = 8899
LOG_LINES = []
T0 = time.time()


def log(msg):
    line = f"[{time.time() - T0:6.1f}s] {msg}"
    print(line, flush=True)
    LOG_LINES.append(line)


def save_log(name):
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        f"marvel_probe_{name}_{dt.datetime.now():%Y%m%d_%H%M%S}.log")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(LOG_LINES) + "\n")
    print(f"\nLog saved to {path}")


def preview(b, n=64):
    text = "".join(chr(c) if 32 <= c < 127 else "." for c in b[:n])
    return f'"{text}" [{b[:32].hex(" ")}{" …" if len(b) > 32 else ""}] ({len(b)} bytes)'


# ---------------------------------------------------------------- PI30
def crc_xmodem(data):
    crc = 0
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) if crc & 0x8000 else crc << 1
            crc &= 0xFFFF
    return crc


def pi30(cmd):
    body = cmd.encode()
    crc = crc_xmodem(body)
    hi, lo = crc >> 8, crc & 0xFF
    hi = hi + 1 if hi in (0x28, 0x0D, 0x0A) else hi
    lo = lo + 1 if lo in (0x28, 0x0D, 0x0A) else lo
    return body + bytes([hi, lo, 0x0D])


# -------------------------------------------------------------- EyBond
def eyb_frame(tid, devcode, devaddr, fc, payload=b""):
    return struct.pack(">HHHBB", tid, devcode, len(payload) + 2, devaddr, fc) + payload


def eyb_heartbeat(tid, interval=60):
    n = dt.datetime.now(dt.timezone.utc)
    p = bytes([n.year - 2000, n.month, n.day, n.hour, n.minute, n.second]) + struct.pack(">H", interval)
    return eyb_frame(tid, 0, 1, 1, p)


def eyb_split(buf):
    out = []
    while len(buf) >= 8:
        tid, dev, wl, addr, fc = struct.unpack(">HHHBB", buf[:8])
        total = wl + 6
        if total < 8 or total > 4096:
            buf = buf[1:]
            continue
        if len(buf) < total:
            break
        out.append((tid, dev, addr, fc, buf[8:total]))
        buf = buf[total:]
    return out, buf


def gateway_guess():
    """Our IP and a guess for the module (the WiFi gateway is x.x.x.1 or the one we route through)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.168.88.88", 9))
        ip = s.getsockname()[0]
    except OSError:
        ip = "0.0.0.0"
    finally:
        s.close()
    return ip


# ---------------------------------------------------------------- scan
async def scan(host, ports, concurrency=400, timeout=1.0):
    sem = asyncio.Semaphore(concurrency)
    found = []

    async def one(p):
        async with sem:
            try:
                r, w = await asyncio.wait_for(asyncio.open_connection(host, p), timeout)
            except Exception:
                return
            banner = b""
            try:
                banner = await asyncio.wait_for(r.read(256), 1.0)
            except Exception:
                pass
            found.append(p)
            log(f"OPEN tcp/{p} {('banner ' + preview(banner)) if banner else ''}")
            w.close()

    await asyncio.gather(*(one(p) for p in ports))
    return sorted(found)


def udp_probe(host):
    log(f"UDP probes to {host}")
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    s.settimeout(1.5)
    for port, msg in [(58899, b"get>server;"), (58899, b"hlk_dd"), (988, b"hlk_dd"), (48899, b"HF-A11ASSISTHREAD"),
                      (49000, b"WIFIKIT-214028-READ")]:
        try:
            s.sendto(msg, (host, port))
            data, addr = s.recvfrom(1024)
            log(f"  udp/{port} {msg!r} -> {preview(data)}")
        except socket.timeout:
            log(f"  udp/{port} {msg!r} -> no reply")
        except OSError as e:
            log(f"  udp/{port} {msg!r} -> {e}")
    s.close()


# -------------------------------------------------------------- eybond
class Session:
    def __init__(self, my_ip, host, variant):
        self.my_ip, self.host, self.variant = my_ip, host, variant
        self.conn = asyncio.Queue()

    async def handle(self, r, w):
        peer = w.get_extra_info("peername")
        log(f"Incoming TCP connection from {peer}")
        await self.conn.put((r, w))

    def drain(self):
        while not self.conn.empty():
            _, w = self.conn.get_nowait()
            w.close()

    async def next_connection(self):
        """Announce to the module (broadcast only as a fallback) and return
        the first connection; extra connections are closed."""
        self.drain()
        self.announce(broadcast=False)
        try:
            r, w = await asyncio.wait_for(self.conn.get(), 8)
        except asyncio.TimeoutError:
            log("No connection after unicast announce, trying broadcast too")
            self.announce(broadcast=True)
            r, w = await asyncio.wait_for(self.conn.get(), 67)
        await asyncio.sleep(1)
        self.drain()
        return r, w

    def announce(self, msg=None, broadcast=True):
        msg = msg or f"set>server={self.my_ip}:{TCP_PORT};".encode()
        log(f"Announce {msg!r} to {self.host}{' + broadcast' if broadcast else ''}")
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.settimeout(1.0)
        bc = ".".join(self.my_ip.split(".")[:3] + ["255"])
        for t in ({self.host, bc, "255.255.255.255"} if broadcast else {self.host}):
            try:
                s.sendto(msg, (t, UDP_PORT))
            except OSError as e:
                log(f"UDP send to {t} failed: {e}")
        try:
            while True:
                data, addr = s.recvfrom(256)
                log(f"UDP reply from {addr[0]}: {data!r}")
        except (socket.timeout, OSError):
            pass
        s.close()


async def read_frames(r, seconds, buf=b""):
    end = time.time() + seconds
    frames = []
    while time.time() < end:
        try:
            chunk = await asyncio.wait_for(r.read(4096), max(0.05, end - time.time()))
        except asyncio.TimeoutError:
            break
        if not chunk:
            log("Module closed the connection")
            return frames, buf, True
        log(f"RX raw {preview(chunk)}")
        buf += chunk
        f, buf = eyb_split(buf)
        for tid, dev, addr, fc, p in f:
            log(f"  frame tid={tid} devcode=0x{dev:04x} addr=0x{addr:02x} fc={fc} payload {preview(p)}")
        frames += f
    return frames, buf, False


async def eybond(host, listen_only=False):
    my_ip = gateway_guess() if host == "192.168.88.88" else None
    if not my_ip or my_ip == "0.0.0.0":
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect((host, 9))
        my_ip = s.getsockname()[0]
        s.close()
    log(f"Laptop IP {my_ip}, module {host}")
    sess = Session(my_ip, host, None)
    server = await asyncio.start_server(sess.handle, "0.0.0.0", TCP_PORT)
    log(f"Listening on TCP {TCP_PORT}")

    variants = [
        ("listen only, module talks first", None),
    ] if listen_only else [
        ("module talks first (no heartbeat from us)", None),
        ("heartbeat then PI30, devaddr 0xFF", (True, 0xFF, 0x0994)),
        ("heartbeat then PI30, devaddr 0x01", (True, 0x01, 0x0994)),
        ("PI30 without heartbeat, devaddr 0xFF, devcode 0", (False, 0xFF, 0x0000)),
        ("heartbeat then PI30, devaddr 0xFF, devcode 0x0102", (True, 0xFF, 0x0102)),
    ]
    tid = 0
    for name, v in variants:
        log(f"=== Variant: {name}")
        try:
            r, w = await sess.next_connection()
        except asyncio.TimeoutError:
            log("Module did not connect within 75 s")
            continue
        frames, buf, closed = await read_frames(r, 5 if v else 70)
        if not closed and v:
            hb, addr, devcode = v
            if hb:
                tid += 1
                w.write(eyb_heartbeat(tid))
                await w.drain()
                log("TX heartbeat")
                frames, buf, closed = await read_frames(r, 3, buf)
            for cmd in ("QPI", "QPIGS"):
                if closed:
                    break
                tid += 1
                fr = eyb_frame(tid, devcode, addr, 4, pi30(cmd))
                w.write(fr)
                await w.drain()
                log(f"TX {cmd} {preview(fr)}")
                frames, buf, closed = await read_frames(r, 8, buf)
        w.close()
        await asyncio.sleep(2)
    server.close()


# ----------------------------------------------------------------- usb
def usb(dev):
    log(f"Opening {dev} (Linux hidraw; run with sudo if permission denied)")
    fd = os.open(dev, os.O_RDWR)
    try:
        for cmd in ("QPI", "QID", "QMOD", "QPIGS", "QPIRI"):
            frame = pi30(cmd)
            for i in range(0, len(frame), 8):
                os.write(fd, frame[i:i + 8].ljust(8, b"\0"))
            data = b""
            end = time.time() + 3
            while time.time() < end and not data.endswith(b"\r"):
                try:
                    import select
                    r, _, _ = select.select([fd], [], [], 0.5)
                    if r:
                        data += os.read(fd, 8).rstrip(b"\0")
                except OSError:
                    break
            log(f"{cmd} -> {preview(data)}")
    finally:
        os.close(fd)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["scan", "eybond", "listen", "usb"])
    ap.add_argument("target", nargs="?", default="192.168.88.88", help="module IP (default 192.168.88.88) or hidraw device")
    ap.add_argument("--all-ports", action="store_true", help="scan all 65535 ports (default: 1-10000 + common)")
    a = ap.parse_args()
    log(f"marvel_probe {a.command} {a.target} on {sys.platform}, Python {sys.version.split()[0]}")
    try:
        if a.command == "scan":
            ports = range(1, 65536) if a.all_ports else sorted(set(range(1, 10001)) | {
                10000, 20108, 48899, 49000, 50000, 58899, 60000, 8899, 18899, 502, 5502})
            found = asyncio.run(scan(a.target, ports))
            log(f"Open TCP ports: {found or 'none'}")
            udp_probe(a.target)
        elif a.command in ("eybond", "listen"):
            asyncio.run(eybond(a.target, listen_only=a.command == "listen"))
        elif a.command == "usb":
            if sys.platform.startswith("win"):
                log("USB test is Linux-only. On Windows use Voltronic's WatchPower PC software over USB.")
            else:
                usb(a.target if a.target.startswith("/dev/") else "/dev/hidraw0")
    except KeyboardInterrupt:
        log("Stopped")
    finally:
        save_log(a.command)


if __name__ == "__main__":
    main()
