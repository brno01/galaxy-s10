"""anvil-s10-gate: the host side of the network path (who may connect and what each role may ask the adb server)."""
import asyncio
import gc
import os
import tempfile
import unittest

from fakes import FakeAdbServer, exchange, frame, load

gate = load("anvil_s10_gate", "anvil-s10-gate")
gate.broker.log = lambda message: None   # keep the test output readable

PERSONAL_ALLOWED = [
    "host:version", "host:devices-l", "host:track-devices", "host:features", "host:tport:serial:SER1",
    "host:transport:SER1", "host:transport-any", "host-serial:SER1:features", "host-serial:SER1:wait-for-any-device",
    "host:get-serialno", "shell:", "shell,v2,TERM=x,raw:input tap 1 1", "shell:nc 127.0.0.1 22",
    "exec:cmd package install -S 3", "sync:", "jdwp:42", "track-jdwp", "tcp:43000", "tcp:5900",
    "localabstract:scrcpy",
]
# everything that makes the server on the HOST open a connection or a listener, or takes the guardian's server down
PERSONAL_REFUSED = [
    "host:kill", "host:connect:192.0.2.1:5555", "host-serial:SER1:connect:192.0.2.1:22", "host:pair:1:192.0.2.1:2",
    "host-serial:tcp:192.0.2.1:5555:connect:192.0.2.9:22", "host:disconnect:", "host:reconnect", "host:mdns:services",
    "host:forward:tcp:0;tcp:1", "host-serial:SER1:forward:tcp:0;localfilesystem:/tmp/x", "host:killforward-all",
    "host:list-forward", "host-usb:killforward:tcp:15900", "host-bogus:x",
    "reverse:forward:tcp:8081;tcp:6080", "reverse:killforward-all", "tcpip:5555", "usb:",
]
WORK_REFUSED = [
    "host:forward:tcp:0;tcp:43000", "host-serial:SER1:forward:tcp:0;tcp:43000", "host:list-forward",
    "host:killforward:tcp:45000", "shell:nc 192.168.1.1 22", "shell:input tap 1 1", "tcp:5900", "tcp:8022",
    "reverse:forward:tcp:1;tcp:22", "host:kill", "shell:pm clear com.termux",
]


def env(role="personal", **extra):
    return {"ANVIL_S10_ROLE": role, "ANVIL_S10_LISTEN": "127.0.0.1:0", "ANVIL_S10_ALLOW": "127.0.0.1", **extra}


class Policy(unittest.TestCase):
    def check(self, role, req, want):
        cfg = gate.settings(env(role))
        ok, why, _ = cfg["decide"](req, cfg)
        self.assertEqual(ok, want, "%s %r: %s" % (role, req, why))

    def test_personal_has_the_whole_phone(self):
        for req in PERSONAL_ALLOWED:
            self.check("personal", req, True)

    def test_personal_cannot_reach_the_host_through_the_server(self):
        for req in PERSONAL_REFUSED:
            self.check("personal", req, False)

    def test_work_keeps_the_broker_policy_and_never_opens_a_listener_on_the_host(self):
        for req in WORK_REFUSED:
            self.check("clubpetro", req, False)
        for req in ("host:devices", "host:transport:SER1", "tcp:43000", "shell:getprop", "sync:"):
            self.check("clubpetro", req, True)

    def test_no_role_can_hide_a_server_command_in_the_serial(self):
        for role in ("personal", "clubpetro"):
            for req in ("host-serial:usb:transport:connect:192.0.2.1:22", "host-serial:tcp:transport:kill",
                        "host-serial:SER1:transport-any"):
                self.check(role, req, False)

    def test_work_packages_come_from_the_environment(self):
        cfg = gate.settings(env("clubpetro", S10_TRABALHO_PACOTES="com.acme"))
        self.assertFalse(cfg["decide"]("shell:pm clear com.other.app", cfg)[0])
        self.assertTrue(cfg["decide"]("shell:pm clear com.acme.app", cfg)[0])


class Settings(unittest.TestCase):
    def test_refuses_to_start_open(self):
        for bad in (env("admin"), env("personal", ANVIL_S10_ALLOW=""), env("personal", ANVIL_S10_ALLOW="10.0.0.0/8"),
                    env("personal", ANVIL_S10_LISTEN="0.0.0.0:15037"), env("personal", ANVIL_S10_LISTEN=":15037"),
                    env("personal", ANVIL_S10_LISTEN="[::]:15037"), env("personal", ANVIL_S10_LISTEN="localhost")):
            with self.assertRaises(ValueError, msg=bad):
                gate.settings(bad)

    def test_upstream_defaults_to_the_stage_one_socket(self):
        self.assertEqual(gate.settings(env())["upstream"], "/run/anvil-s10/adb.sock")
        self.assertEqual(gate.settings(env("clubpetro"))["upstream"], "/run/anvil-s10/adb.sock")


class OverTcp(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.adb = FakeAdbServer(os.path.join(self.dir.name, "adb.sock"))
        await self.adb.start()
        self.servers = [self.adb.server]

    async def asyncTearDown(self):
        for server in self.servers:
            server.close()
        self.dir.cleanup()

    async def open_gate(self, role="personal", **extra):
        server = await gate.start(gate.settings(env(role, **{"ANVIL_S10_UPSTREAM": self.adb.path, **extra})))
        self.servers.append(server)
        return server.sockets[0].getsockname()[1]

    async def test_the_answer_survives_a_garbage_collection_while_waiting(self):
        release = asyncio.Event()

        async def late(reader, writer):
            await reader.read()
            await release.wait()
            writer.write(b"OKAY")
            writer.close()

        path = os.path.join(self.dir.name, "late.sock")
        self.servers.append(await asyncio.start_unix_server(late, path=path))
        server = await gate.start(gate.settings(env(ANVIL_S10_UPSTREAM=path)))
        self.servers.append(server)
        answer = asyncio.ensure_future(exchange("127.0.0.1", server.sockets[0].getsockname()[1], "host:version"))
        await asyncio.sleep(0.1)
        gc.collect()
        release.set()
        self.assertEqual(await answer, b"OKAY")

    async def test_long_lived_host_services_stay_open_and_get_nothing_else_from_the_client(self):
        """track-devices and wait-for: the real server closes them as soon as it reads EOF."""
        received = []

        async def tracker(reader, writer):
            writer.write(b"OKAY0000")
            try:
                received.append(await asyncio.wait_for(reader.read(18 + 100), 0.2))
                while True:
                    chunk = await asyncio.wait_for(reader.read(100), 0.2)
                    if not chunk:
                        writer.close()
                        return
                    received.append(chunk)
            except TimeoutError:
                writer.write(b"update")
                writer.close()

        path = os.path.join(self.dir.name, "tracker.sock")
        self.servers.append(await asyncio.start_unix_server(tracker, path=path))
        port = await self.open_gate(ANVIL_S10_UPSTREAM=path)
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        writer.write(frame("host:track-devices") + frame("host:kill"))
        self.assertEqual(await asyncio.wait_for(reader.read(), 5), b"OKAY0000update")
        writer.close()
        self.assertEqual(b"".join(received), frame("host:track-devices"))

    async def test_allowed_address_is_served(self):
        port = await self.open_gate()
        self.assertEqual(await exchange("127.0.0.1", port, "host:version"), b"OKAY00040029")

    async def test_other_address_is_refused_and_never_reaches_adb(self):
        port = await self.open_gate(ANVIL_S10_ALLOW="198.51.100.11")
        answer = await exchange("127.0.0.1", port, "host:version")
        self.assertTrue(answer.startswith(b"FAIL"), answer)
        self.assertIn(b"anvil-s10", answer)
        self.assertNotIn(b"trabalho", answer)
        self.assertEqual(self.adb.requests, [])

    async def test_refused_request_after_the_transport_never_reaches_adb(self):
        port = await self.open_gate("clubpetro")
        answer = await exchange("127.0.0.1", port, "host:transport:SER1", "shell:nc 192.168.1.1 22")
        self.assertIn(b"FAIL", answer)
        self.assertEqual(self.adb.requests, ["host:transport:SER1"])


if __name__ == "__main__":
    unittest.main()
