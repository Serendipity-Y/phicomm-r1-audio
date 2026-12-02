"""Local compatibility launcher for an installed Stream To Speaker and Phicomm R1."""
import argparse
import ctypes
import http.client
import http.server
import ipaddress
import json
import os
import re
import socket
import struct
import subprocess
import tempfile
import threading
import time
import xml.etree.ElementTree as ET
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit
from xml.sax.saxutils import escape

DEFAULT_APP = Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "Stream To Speaker" / "stream-to-speaker.exe"
NAME = "斐讯 R1 (DLNA 兼容)"
BRIDGE_PORT = 15924
APP_PORT = 15922
WAV_DATA_BYTES = 176400 * 3600
WAV_FILE_BYTES = WAV_DATA_BYTES + 44
CONTROL_PATHS = {f"/service/{name}_control" for name in ("AVTransport", "RenderingControl", "ConnectionManager")}
EVENT_PATHS = {f"/service/{name}_event" for name in ("AVTransport", "RenderingControl")}


@dataclass(frozen=True)
class AudioOffer:
    uri: str
    path: str


class Bridge:
    def __init__(self, speaker, port):
        self.speaker = speaker
        self.port = port
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as route:
            route.connect((speaker, port))
            self.local = route.getsockname()[0]
        self.public = f"http://{self.local}:{BRIDGE_PORT}"
        self.clip_url = f"{self.public}/r1.wav"
        self.offer = None
        with closing(self.r1_connection()) as device:
            device.request("GET", "/description.xml")
            response = device.getresponse()
            if response.status != 200:
                raise RuntimeError("R1 的 DLNA 描述地址没有返回 HTTP 200。")
            description = response.read(65536).decode("utf-8")
        if "MediaRenderer:" not in description or any(path not in description for path in CONTROL_PATHS):
            raise RuntimeError("设备描述不符合此 R1 兼容层支持的 DLNA 接收端。")
        self.description = re.sub(r"<friendlyName>[^<]*</friendlyName>", f"<friendlyName>{NAME}</friendlyName>", description).encode()

    def r1_connection(self, timeout=5):
        return http.client.HTTPConnection(self.speaker, self.port, timeout=timeout, source_address=(self.local, 0))

    def for_stream(self, data):
        offer = self.offer
        if offer:
            return data.replace(self.clip_url.encode(), escape(offer.uri).encode())
        return data


class Request(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    @property
    def bridge(self):
        return self.server.bridge

    def setup(self):
        super().setup()
        self.connection.settimeout(6)

    def reply(self, status, data=b"", mime="text/plain", extra=None, length=None):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data) if length is None else length))
        self.send_header("Connection", "close")
        for key, value in (extra or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.close_connection = True
        if data:
            self.wfile.write(data)

    def local_request(self):
        return self.server.loopback and self.client_address[0] == "127.0.0.1"

    def speaker_request(self):
        return not self.server.loopback and self.client_address[0] == self.bridge.speaker

    def body(self):
        length = int(self.headers.get("Content-Length", "0"))
        if not 0 <= length <= 65536:
            raise ValueError("invalid request length")
        return self.rfile.read(length)

    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        if self.local_request() and self.path == "/description.xml":
            self.reply(200, self.bridge.description, "text/xml; charset=utf-8")
        elif self.speaker_request() and self.path == "/r1.wav":
            self.serve_audio()
        else:
            self.reply(404)

    def do_HEAD(self):
        if self.speaker_request() and self.path == "/r1.wav" and self.bridge.offer:
            self.reply(200, mime="audio/wav", extra={"TransferMode.dlna.org": "Streaming"}, length=WAV_FILE_BYTES)
        else:
            self.reply(404)

    def do_POST(self):
        if not self.local_request() or self.path not in CONTROL_PATHS:
            self.reply(404)
            return
        offer = None
        try:
            body = self.body()
            action = self.headers["SOAPACTION"]
            if "#SetAVTransportURI" in action:
                url = ET.fromstring(body).findtext(".//CurrentURI")
                source = urlsplit(url)
                if source.hostname not in ("127.0.0.1", self.bridge.local) or source.port != APP_PORT or source.path != "/stream.raw":
                    raise ValueError("unexpected Stream audio URL")
                offer = AudioOffer(url, source.path + ("?" + source.query if source.query else ""))
                self.bridge.offer = offer
                body = body.replace(escape(url).encode(), self.bridge.clip_url.encode())
            elif "#Stop" in action:
                self.bridge.offer = None
            with closing(self.bridge.r1_connection()) as upstream:
                upstream.request("POST", self.path, body, {
                    "SOAPACTION": action, "Content-Type": "text/xml; charset=utf-8", "Connection": "close",
                })
                response = upstream.getresponse()
                data = response.read(262144)
                if response.status != 200 and offer and self.bridge.offer is offer:
                    self.bridge.offer = None
                self.reply(response.status, self.bridge.for_stream(data), "text/xml; charset=utf-8")
        except (OSError, ValueError, AttributeError, ET.ParseError, http.client.HTTPException):
            if offer and self.bridge.offer is offer:
                self.bridge.offer = None
            self.reply(502)

    def do_SUBSCRIBE(self):
        self.relay_subscription()

    def do_UNSUBSCRIBE(self):
        self.relay_subscription()

    def relay_subscription(self):
        if not self.local_request() or self.path not in EVENT_PATHS:
            self.reply(404)
            return
        sid = self.headers.get("SID")
        if self.command == "SUBSCRIBE" and self.headers.get("CALLBACK"):
            fields = f"CALLBACK: <{self.bridge.public}/events>\r\nNT: upnp:event\r\n"
        elif sid:
            fields = f"SID: {sid}\r\n"
        else:
            self.reply(412)
            return
        if self.command == "SUBSCRIBE":
            fields += "TIMEOUT: Second-1800\r\n"
        try:
            bridge = self.bridge
            with socket.create_connection((bridge.speaker, bridge.port), timeout=5, source_address=(bridge.local, 0)) as device:
                message = (f"{self.command} {self.path} HTTP/1.1\r\nHost: {bridge.speaker}:{bridge.port}\r\n"
                           f"{fields}Content-Length: 0\r\nConnection: close\r\n\r\n")
                device.sendall(message.encode("ascii"))
                code, headers = subscription_headers(device)
                # R1 has already returned the SID. Send it to Stream so Stream can acknowledge
                # the initial NOTIFY, which is what lets R1 finish closing this socket.
                self.reply(code, extra=headers)
                if code == 200 and self.command == "SUBSCRIBE":
                    try:
                        device.recv(1)
                    except OSError:
                        pass
        except (OSError, ValueError):
            self.close_connection = True

    def do_NOTIFY(self):
        if not self.speaker_request() or self.path != "/events":
            self.reply(404)
            return
        try:
            data = self.bridge.for_stream(self.body())
            headers = {key: self.headers[key] for key in ("SID", "SEQ", "NT", "NTS", "Content-Type") if key in self.headers}
            with closing(http.client.HTTPConnection("127.0.0.1", APP_PORT, timeout=5)) as app:
                app.request("NOTIFY", "/gena", data, headers)
                code = app.getresponse().status
            self.reply(code)
        except (OSError, ValueError, http.client.HTTPException):
            self.reply(502)

    def serve_audio(self):
        offer = self.bridge.offer
        if not offer:
            self.reply(404)
            return
        try:
            with closing(http.client.HTTPConnection("127.0.0.1", APP_PORT, timeout=6)) as app:
                app.request("GET", offer.path)
                response = app.getresponse()
                if response.status != 200:
                    self.reply(response.status)
                    return
                head = bytearray(response.read(44))
                if len(head) != 44 or head[:4] != b"RIFF" or head[8:12] != b"WAVE" or head[36:40] != b"data":
                    self.reply(502)
                    return
                struct.pack_into("<I", head, 4, WAV_FILE_BYTES - 8)
                struct.pack_into("<I", head, 40, WAV_DATA_BYTES)
                self.reply(200, mime="audio/wav", extra={"TransferMode.dlna.org": "Streaming"}, length=WAV_FILE_BYTES)
                self.wfile.write(head)
                remaining = WAV_DATA_BYTES
                while remaining and self.bridge.offer is offer:
                    chunk = response.read1(min(16384, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
        except (OSError, http.client.HTTPException):
            self.close_connection = True


def subscription_headers(device):
    buffer = bytearray()
    while b"\r\n\r\n" not in buffer and len(buffer) <= 8192:
        packet = device.recv(1024)
        if not packet:
            break
        buffer.extend(packet)
    header, marker, _ = buffer.partition(b"\r\n\r\n")
    if not marker:
        raise ValueError("incomplete R1 subscription response")
    status, *lines = header.decode("latin-1").split("\r\n")
    fields = {}
    for line in lines:
        key, _, value = line.partition(":")
        if key.upper() in ("SID", "TIMEOUT"):
            fields[key] = value.strip()
    return int(status.split()[1]), fields


def configured_output():
    original = Path(os.environ["APPDATA"]) / "StreamToSpeaker" / "config.json"
    try:
        config = json.loads(original.read_text(encoding="utf-8"))
        return (config.get("sound_place") or {}).get("pc_output") or config.get("pc_output")
    except (OSError, ValueError, AttributeError):
        return None


def launch(bridge, app_path):
    if not app_path.is_file():
        raise RuntimeError("找不到已安装的 Stream To Speaker。")
    with http.server.ThreadingHTTPServer(("127.0.0.1", BRIDGE_PORT), Request) as loopback, \
            http.server.ThreadingHTTPServer((bridge.local, BRIDGE_PORT), Request) as lan, \
            tempfile.TemporaryDirectory(prefix="r1-dlna-") as state:
        for server, is_loopback in ((loopback, True), (lan, False)):
            server.bridge = bridge
            server.loopback = is_loopback
            threading.Thread(target=server.serve_forever, daemon=True).start()
        root = Path(state)
        roaming = root / "roaming"
        settings_dir = roaming / "StreamToSpeaker"
        settings_dir.mkdir(parents=True)
        local = root / "local"
        local.mkdir()
        pc_output = configured_output()
        settings = {
            "privacy_mode": False,
            "check_for_updates": False,
            "auto_reconnect_on_drop": False,
            "onboarding_dismissed": True,
            "pc_output": pc_output,
            "sound_place": {"first_run_done": True, "pc_output": pc_output},
            "manual_speakers": [{
                "kind": "upnp", "name": NAME, "host": f"http://127.0.0.1:{BRIDGE_PORT}/description.xml", "port": 0,
            }],
        }
        (settings_dir / "config.json").write_text(json.dumps(settings, ensure_ascii=False), encoding="utf-8")
        env = dict(os.environ, APPDATA=str(roaming), LOCALAPPDATA=str(local))
        args = [str(app_path), "--no-discovery", "--no-airplay", "--no-sendspin", "--bind", "127.0.0.1",
                "--port", str(APP_PORT), "--player", NAME, "--no-tray"]
        started = time.monotonic()
        try:
            with subprocess.Popen(args, env=env) as app:
                result = app.wait()
                if result or time.monotonic() - started < 2:
                    raise RuntimeError("Stream 没有正常启动。请先从系统托盘退出其他 Stream 实例，再重新打开。")
        finally:
            bridge.offer = None
            for server in (lan, loopback):
                server.shutdown()


def main():
    parser = argparse.ArgumentParser(description="通过本地兼容层连接斐讯 R1 的 DLNA 接收端。")
    parser.add_argument("--speaker", required=True, type=ipaddress.IPv4Address, help="R1 在同一局域网中的 IPv4 地址")
    parser.add_argument("--speaker-port", type=int, default=38520, help="设备描述端口，默认 38520")
    parser.add_argument("--stream-exe", type=Path, default=DEFAULT_APP, help="已安装的 stream-to-speaker.exe 路径")
    args = parser.parse_args()
    if not 1 <= args.speaker_port <= 65535:
        parser.error("--speaker-port 必须在 1 到 65535 之间")
    try:
        launch(Bridge(str(args.speaker), args.speaker_port), args.stream_exe.resolve())
    except (OSError, RuntimeError, ValueError, http.client.HTTPException) as error:
        ctypes.windll.user32.MessageBoxW(None, f"启动失败\n\n{error}", NAME, 0x10)


if __name__ == "__main__":
    main()

