"""Test doubles and loaders shared by the gate and proxy tests."""
import asyncio
import importlib.machinery
import importlib.util
import os
import struct
import sys

ADB_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True


def load(name, *parts):
    loader = importlib.machinery.SourceFileLoader(name, os.path.join(ADB_DIR, *parts))
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def frame(text):
    data = text.encode() if isinstance(text, str) else text
    return b"%04x" % len(data) + data


class FakeAdbServer:
    """Enough of the adb server protocol: host queries, transport selection and `tcp:N` device streams, which are
    connected to a local TCP server standing for the port on the phone."""

    def __init__(self, path, serial="SER1"):
        self.path, self.serial, self.requests, self.server = path, serial, [], None
        self.running = set()

    async def start(self):
        self.server = await asyncio.start_unix_server(self.handle, path=self.path)

    async def handle(self, reader, writer):
        self.running.add(asyncio.current_task())
        try:
            while True:
                req = (await reader.readexactly(int(await reader.readexactly(4), 16))).decode()
                self.requests.append(req)
                if req.startswith("host:tport:"):
                    writer.write(b"OKAY" + struct.pack("<Q", 7))
                    continue
                if req.startswith("host:transport"):
                    if req == "host:transport:GONE":
                        writer.write(b"FAIL" + frame("device 'GONE' not found"))
                        break
                    writer.write(b"OKAY")
                    continue
                if req.endswith("get-serialno"):
                    if "GONE" in req:
                        writer.write(b"FAIL" + frame("device 'GONE' not found"))
                    else:
                        writer.write(b"OKAY" + frame(self.serial))
                    break
                if req == "host:version":
                    writer.write(b"OKAY" + frame("0029"))
                    break
                if req.startswith("tcp:"):
                    await self.stream(int(req[4:]), reader, writer)
                    break
                writer.write(b"OKAY" + frame("done " + req.split(":")[0]))
                break
            await writer.drain()
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        finally:
            writer.close()

    async def stream(self, port, reader, writer):
        try:
            phone_reader, phone_writer = await asyncio.open_connection("127.0.0.1", port)
        except OSError:
            writer.write(b"FAIL" + frame("closed"))
            return
        writer.write(b"OKAY")

        async def copy(src, dst):
            while data := await src.read(4096):
                dst.write(data)
                await dst.drain()
            dst.write_eof()

        await asyncio.gather(copy(reader, phone_writer), copy(phone_reader, writer))
        phone_writer.close()


async def exchange(host, port, *requests, body=b""):
    """Send the requests on one TCP connection, half-close, return everything received."""
    reader, writer = await asyncio.open_connection(host, port)
    writer.write(b"".join(frame(r) for r in requests) + body)
    writer.write_eof()
    data = await asyncio.wait_for(reader.read(), 5)
    writer.close()
    return data
