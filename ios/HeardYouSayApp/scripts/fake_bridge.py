#!/usr/bin/env python3
"""Stand-in for mac/hys-bridge in development: sends a short synthetic bathroom walkthrough to the app as the
bridge would (start, growing volatile text, final sentences, end, close frame). No audio, no speech recognition.

    python3 -I ios/HeardYouSayApp/scripts/fake_bridge.py [--port 47800] [--pace 1.0] [--sessions 2]

--sessions 2 serves two walkthroughs one after the other (contractor A, then contractor B) for the evening comparison.
"""
import argparse, base64, hashlib, json, socket, time

SENTENCES_A = [
    "So the vanity and top, installed, forty-two hundred.",
    "Toilet's six-fifty, new, installed.",
    "And the tile, we'll figure out once you pick one.",
    "Baseboard is three-fifty a foot, about sixty feet.",
    "Painting is on you, we don't do paint.",
    "Permit is three-fifty, I pull it myself.",
    "Exhaust fan is two-eighty, no, make it three-twenty with the light.",
]
SENTENCES_B = [
    "Vanity and top, installed, forty-eight hundred.",
    "Toilet, new, installed, five-eighty.",
    "Tile is fourteen a square foot.",
    "Baseboard, two-fifty a foot, sixty feet.",
    "Exhaust fan with the light, three-forty.",
    "Shower glass door, twenty-nine hundred.",
]
GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def frame(payload: bytes, opcode: int = 0x1) -> bytes:
    n = len(payload)
    head = bytes([0x80 | opcode])
    if n < 126:
        head += bytes([n])
    elif n < 65536:
        head += bytes([126]) + n.to_bytes(2, "big")
    else:
        head += bytes([127]) + n.to_bytes(8, "big")
    return head + payload


def handshake(conn: socket.socket) -> None:
    req = b""
    while b"\r\n\r\n" not in req:
        chunk = conn.recv(4096)
        if not chunk:
            raise ConnectionError("client left during handshake")
        req += chunk
    key = next(l.split(":", 1)[1].strip() for l in req.decode().split("\r\n") if l.lower().startswith("sec-websocket-key:"))
    accept = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
    conn.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                  f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=47800)
    ap.add_argument("--pace", type=float, default=1.0, help="multiply all pauses")
    ap.add_argument("--sessions", type=int, default=1, help="walkthroughs to serve one after the other (A, then B)")
    a = ap.parse_args()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", a.port))
    srv.listen(1)
    for n in range(a.sessions):
        print(f"fake bridge on ws://127.0.0.1:{a.port}, waiting for the app (session {n + 1})", flush=True)
        serve(srv, SENTENCES_A if n % 2 == 0 else SENTENCES_B, a.pace)


def serve(srv: socket.socket, sentences: list, pace: float) -> None:
    conn, _ = srv.accept()
    handshake(conn)
    t0 = time.time()
    seq = 0

    def send(obj: dict) -> None:
        obj["wall"] = round(time.time() - t0, 2)
        conn.sendall(frame(json.dumps(obj).encode()))

    send({"type": "start", "duration": 40.0})
    clock = 1.0
    time.sleep(1.0 * pace)
    for s in sentences:
        words = s.split()
        start = clock
        for i in range(1, len(words) + 1):
            seq += 1
            clock += 0.28
            send({"type": "volatile", "text": " ".join(words[:i]).rstrip(".,"), "start": round(start, 2), "end": round(clock, 2), "seq": seq})
            time.sleep(0.28 * pace)
        seq += 1
        send({"type": "final", "text": s, "start": round(start, 2), "end": round(clock, 2), "seq": seq})
        print(f"final {seq}: {s}", flush=True)
        clock += 2.5
        time.sleep(2.5 * pace)
    send({"type": "end"})
    conn.sendall(frame((1000).to_bytes(2, "big"), opcode=0x8))
    time.sleep(0.5)
    conn.close()
    print("end", flush=True)


if __name__ == "__main__":
    main()
