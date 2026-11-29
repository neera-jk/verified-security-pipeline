#!/bin/bash
set -eux

# This instance has no outbound access at all, so nothing can be installed here.
# Everything below uses only what ships on the Amazon Linux 2023 image.

# Port 22 belongs to the decoy, so the real sshd must give it up. There is no
# other way in: to change this instance you destroy and recreate it.
systemctl stop sshd || true
systemctl disable sshd || true

mkdir -p /opt/honeypot

cat > /opt/honeypot/honeypot.py <<'PYEOF'
#!/usr/bin/env python3
"""Team 13 honeypot.

Port 22 answers like an SSH server, records who connected and what they sent,
then hangs up. Port 2222 serves that record back as plain text, and the
security group only lets the main instance reach it.

There is no SSH on this box, so anything printed here is also sent to the
serial console, where aws ec2 get-console-output can read it without a login.
"""
import datetime
import os
import socket
import sys
import threading
import time

LOG = "/var/log/team13-honeypot.log"
BANNER = b"SSH-2.0-OpenSSH_8.7\r\n"
_lock = threading.Lock()


def say(message):
    """Print to stdout, which systemd forwards to the serial console."""
    print("team13-honeypot: " + message, flush=True)


def log(message):
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with _lock:
        with open(LOG, "a") as handle:
            handle.write(stamp + " " + message + "\n")


def listen_on(port, backlog):
    """Bind, retrying for a minute in case the port is still being released."""
    deadline = time.time() + 60
    while True:
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.bind(("0.0.0.0", port))
            sock.listen(backlog)
            say("listening on port " + str(port))
            return sock
        except OSError as err:
            sock.close()
            if time.time() >= deadline:
                say("could not bind port " + str(port) + ": " + str(err))
                raise
            say("port " + str(port) + " busy, retrying: " + str(err))
            time.sleep(3)


def handle_decoy(conn, addr):
    peer = addr[0]
    try:
        conn.settimeout(5)
        conn.sendall(BANNER)
        raw = conn.recv(512)
        seen = raw.decode("utf-8", "replace").strip().replace("\n", " ")[:200]
        log("attempt from " + peer + " client=" + (seen if seen else "none"))
    except Exception as err:
        log("attempt from " + peer + " ended=" + type(err).__name__)
    finally:
        try:
            conn.close()
        except Exception:
            pass


def serve_log(sock):
    while True:
        conn, _ = sock.accept()
        try:
            conn.settimeout(5)
            conn.recv(2048)
            if os.path.exists(LOG):
                with open(LOG, "rb") as handle:
                    body = handle.read()
            else:
                body = b"no attempts recorded yet\n"
            head = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: text/plain; charset=utf-8\r\n"
                "Content-Length: " + str(len(body)) + "\r\n"
                "Connection: close\r\n\r\n"
            )
            conn.sendall(head.encode("ascii") + body)
        except Exception:
            pass
        finally:
            try:
                conn.close()
            except Exception:
                pass


def serve_decoy(sock):
    while True:
        conn, addr = sock.accept()
        worker = threading.Thread(target=handle_decoy, args=(conn, addr))
        worker.daemon = True
        worker.start()


try:
    say("starting, python " + sys.version.split()[0])
    log_sock = listen_on(2222, 16)
    decoy_sock = listen_on(22, 64)
    log("decoy listening on port 22, log server on port 2222")
    threading.Thread(target=serve_log, args=(log_sock,), daemon=True).start()
    say("ready")
    serve_decoy(decoy_sock)
except Exception as err:
    say("FAILED: " + type(err).__name__ + ": " + str(err))
    raise
PYEOF

chmod 755 /opt/honeypot/honeypot.py

# After=network.target, not network-online.target. With no outbound route the
# online check can never succeed, which would leave this service never started
# after a reboot. StartLimitIntervalSec=0 stops systemd giving up on restarts.
# StandardOutput goes to the console because there is no SSH to read logs over.
cat > /etc/systemd/system/team13-honeypot.service <<'UNITEOF'
[Unit]
Description=Team 13 honeypot decoy and log server
After=network.target
StartLimitIntervalSec=0

[Service]
Type=simple
ExecStart=/usr/bin/python3 /opt/honeypot/honeypot.py
Restart=always
RestartSec=5
StandardOutput=journal+console
StandardError=journal+console

[Install]
WantedBy=multi-user.target
UNITEOF

chmod 644 /etc/systemd/system/team13-honeypot.service
systemctl daemon-reload
systemctl enable --now team13-honeypot

echo "honeypot ready $(date)" > /var/log/team13-honeypot-ready
