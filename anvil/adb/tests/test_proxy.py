"""anvil-s10-adb-proxy, end to end: client -> proxy (container) -> gate (host) -> adb server (fake) -> phone port.

The requests are the ones the real adb client sends (client/adb_client.cpp, client/commandline.cpp): every command
with a serial switches the transport first and then sends `host:forward:...` on the same connection, and reads two
OKAYs followed, for tcp:0, by the allocated port."""
import asyncio
import gc
import os
import tempfile
import unittest

from fakes import FakeAdbServer, exchange, frame, load

gate = load("anvil_s10_gate", "anvil-s10-gate")
gate.broker.log = lambda message: None   # keep the test output readable
proxy = load("anvil_s10_adb_proxy", "container", "anvil-s10-adb-proxy")

SWITCH = "host:tport:serial:SER1"
SWITCHED = b"OKAY" + (7).to_bytes(8, "little")


class Chain(unittest.IsolatedAsyncioTestCase):
    role = "personal"

    async def asyncSetUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.adb = FakeAdbServer(os.path.join(self.dir.name, "adb.sock"))
        await self.adb.start()
        cfg = gate.settings({"ANVIL_S10_ROLE": self.role, "ANVIL_S10_LISTEN": "127.0.0.1:0",
                             "ANVIL_S10_ALLOW": "127.0.0.1", "ANVIL_S10_UPSTREAM": self.adb.path})
        self.gate = await gate.start(cfg)
        self.proxy = proxy.Proxy("127.0.0.1", self.gate.sockets[0].getsockname()[1])
        server = await asyncio.start_server(self.proxy.handle, "127.0.0.1", 0)
        self.servers = [self.adb.server, self.gate, server]
        self.port = server.sockets[0].getsockname()[1]

    async def asyncTearDown(self):
        await self.proxy.close()
        for server in self.servers:
            server.close()
        self.dir.cleanup()

    async def adb_cmd(self, *requests, body=b""):
        return await exchange("127.0.0.1", self.port, *requests, body=body)

    async def phone_port(self, greeting=b"vm:"):
        """A TCP service standing for a port on the phone (the Dart VM service)."""
        async def echo(reader, writer):
            writer.write(greeting + await reader.read())
            writer.close()
        server = await asyncio.start_server(echo, "127.0.0.1", 0)
        self.servers.append(server)
        return server.sockets[0].getsockname()[1]

    async def forward(self, local, remote_port, *prefix, verb="forward:"):
        prefix = prefix or (SWITCH, "host:")
        *switch, host = prefix
        return await self.adb_cmd(*switch, "%s%stcp:%s;tcp:%d" % (host, verb, local, remote_port))


class Forwarding(Chain):
    async def test_forward_tcp0_returns_a_port_in_the_container_that_reaches_the_phone(self):
        remote = await self.phone_port()
        answer = await self.forward(0, remote)
        self.assertTrue(answer.startswith(SWITCHED + b"OKAYOKAY"), answer)
        payload = answer[len(SWITCHED) + 8:]
        local = int(payload[4:])
        self.assertEqual(int(payload[:4], 16), len(payload) - 4)
        reader, writer = await asyncio.open_connection("127.0.0.1", local)
        writer.write(b"GET /")
        writer.write_eof()
        self.assertEqual(await asyncio.wait_for(reader.read(), 5), b"vm:GET /")
        writer.close()
        self.assertEqual(self.adb.requests[-2:], ["host:transport:SER1", "tcp:%d" % remote])

    async def test_no_forward_is_ever_created_on_the_host(self):
        await self.forward(0, 43000)
        self.assertFalse([r for r in self.adb.requests if "forward" in r], self.adb.requests)

    async def test_explicit_local_port_answers_two_okays_and_no_port(self):
        free = await asyncio.start_server(lambda r, w: None, "127.0.0.1", 0)
        local = free.sockets[0].getsockname()[1]
        free.close()
        await free.wait_closed()
        self.assertEqual(await self.forward(local, 43000), SWITCHED + b"OKAYOKAY")

    async def test_list_has_the_format_flutter_parses(self):
        answer = await self.forward(0, 43000)
        local = int(answer[len(SWITCHED) + 12:])
        listing = await self.adb_cmd("host:list-forward")
        self.assertEqual(listing, b"OKAY" + frame("SER1 tcp:%d tcp:43000\n" % local))

    async def test_forms_without_a_serial_resolve_it(self):
        for prefix in (("host:",), ("host-usb:",), ("host-serial:SER1:",), ("host:tport:any", "host:"),
                       ("host:transport-any", "host:")):
            answer = await self.forward(0, 43000, *prefix)
            self.assertIn(b"OKAYOKAY", answer, prefix)
        listing = (await self.adb_cmd("host:list-forward")).decode()
        self.assertEqual(listing.count("SER1 tcp:"), 5, listing)

    async def test_killforward_closes_the_port(self):
        local = int((await self.forward(0, 43000))[len(SWITCHED) + 12:])
        answer = await self.adb_cmd(SWITCH, "host:killforward:tcp:%d" % local)
        self.assertEqual(answer, SWITCHED + b"OKAYOKAY")
        with self.assertRaises(ConnectionError):
            await asyncio.open_connection("127.0.0.1", local)
        self.assertEqual(await self.adb_cmd("host:list-forward"), b"OKAY0000")
        self.assertIn(b"not found", await self.adb_cmd("host:killforward:tcp:%d" % local))

    async def test_killforward_all(self):
        await self.forward(0, 43000)
        await self.forward(0, 43001)
        self.assertEqual(await self.adb_cmd("host:killforward-all"), b"OKAYOKAY")
        self.assertEqual(await self.adb_cmd("host:list-forward"), b"OKAY0000")

    async def test_rebind_replaces_the_target_and_norebind_refuses(self):
        first, second = await self.phone_port(b"one:"), await self.phone_port(b"two:")
        answer = await self.forward(0, first)
        local = int(answer[len(SWITCHED) + 12:])
        self.assertIn(b"cannot rebind", await self.forward(local, second, verb="forward:norebind:"))
        await self.forward(local, second)
        reader, writer = await asyncio.open_connection("127.0.0.1", local)
        writer.write_eof()
        self.assertEqual(await asyncio.wait_for(reader.read(), 5), b"two:")
        writer.close()

    async def test_refusals(self):
        self.assertIn(b"FAIL", await self.forward(0, 1, "host:transport:GONE", "host:"))
        self.assertIn(b"FAIL", await self.adb_cmd("host-serial:GONE:forward:tcp:0;tcp:1"))
        self.assertIn(b"FAIL", await self.adb_cmd("host:forward:localfilesystem:/tmp/x;tcp:1"))
        self.assertIn(b"FAIL", await self.adb_cmd("host:forward:tcp:0"))


class Passthrough(Chain):
    async def test_queries_and_device_streams_go_through(self):
        self.assertEqual(await self.adb_cmd("host:version"), b"OKAY00040029")
        self.assertEqual(await self.adb_cmd(SWITCH, "shell:getprop"), SWITCHED + b"OKAY" + frame("done shell"))

    async def test_the_gate_refusal_reaches_the_client(self):
        self.assertIn(b"FAIL", await self.adb_cmd("host:kill"))

    async def test_unreachable_host_says_so(self):
        self.proxy.upstream = ("127.0.0.1", 1)
        answer = await self.adb_cmd("host:version")
        self.assertTrue(answer.startswith(b"FAIL"), answer)
        self.assertIn(b"anvil-s10", answer)


class SlowAnswers(Chain):
    """A client that already half-closed leaves nobody but the handler itself referring to it: asyncio only keeps
    weak references to tasks, so a garbage collection would silently drop the answer."""

    async def test_the_answer_survives_a_garbage_collection_while_waiting(self):
        release = asyncio.Event()

        async def late(reader, writer):
            await reader.read()
            await release.wait()
            writer.write(b"OKAY")
            writer.close()

        server = await asyncio.start_server(late, "127.0.0.1", 0)
        self.servers.append(server)
        for name, upstream_port in (("proxy", server.sockets[0].getsockname()[1]),):
            self.proxy.upstream = ("127.0.0.1", upstream_port)
            answer = asyncio.ensure_future(self.adb_cmd("host:version"))
            await asyncio.sleep(0.1)
            gc.collect()
            release.set()
            self.assertEqual(await answer, b"OKAY", name)


class WorkRole(Chain):
    role = "clubpetro"

    async def test_app_ports_are_forwarded_and_the_guardians_are_not(self):
        answer = await self.forward(0, 5900)
        local = int(answer[len(SWITCHED) + 12:])
        reader, writer = await asyncio.open_connection("127.0.0.1", local)
        self.assertEqual(await asyncio.wait_for(reader.read(), 5), b"")   # the gate refuses tcp:5900
        writer.close()
        self.assertNotIn("tcp:5900", self.adb.requests)


if __name__ == "__main__":
    unittest.main()
