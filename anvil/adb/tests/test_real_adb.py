"""The same chain driven by the real adb client. Skipped unless ANVIL_ADB names an adb binary (it is not part of the
repository): ANVIL_ADB=/path/platform-tools/adb python3 test_real_adb.py"""
import asyncio
import os
import tempfile
import unittest

from test_proxy import Chain

ADB = os.environ.get("ANVIL_ADB", "")


@unittest.skipUnless(ADB, "ANVIL_ADB not set")
class RealClient(Chain):
    async def run_adb(self, *args):
        with tempfile.TemporaryDirectory() as home:
            process = await asyncio.create_subprocess_exec(
                ADB, "-P", str(self.port), *args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
                env={"HOME": home, "PATH": os.environ["PATH"]})
            out, err = await asyncio.wait_for(process.communicate(), 20)
        return process.returncode, out.decode(), err.decode()

    async def test_forward_list_and_remove_like_flutter(self):
        remote = await self.phone_port()
        code, out, err = await self.run_adb("-s", "SER1", "forward", "tcp:0", "tcp:%d" % remote)
        self.assertEqual((code, err), (0, ""))
        local = int(out)                                  # Flutter parses stdout as the port
        reader, writer = await asyncio.open_connection("127.0.0.1", local)
        writer.write(b"ws")
        writer.write_eof()
        self.assertEqual(await asyncio.wait_for(reader.read(), 5), b"vm:ws")
        writer.close()
        code, out, _ = await self.run_adb("-s", "SER1", "forward", "--list")
        self.assertEqual(out.strip(), "SER1 tcp:%d tcp:%d" % (local, remote))
        self.assertEqual(await self.run_adb("-s", "SER1", "forward", "--remove", "tcp:%d" % local), (0, "", ""))
        self.assertEqual((await self.run_adb("forward", "--list"))[1].strip(), "")

    async def test_fixed_port_and_no_device_selected(self):
        code, out, err = await self.run_adb("forward", "tcp:0", "tcp:43000")
        self.assertEqual((code, err), (0, ""))
        self.assertGreater(int(out), 0)

    async def test_refusals_are_errors(self):
        code, _, err = await self.run_adb("-s", "GONE", "forward", "tcp:0", "tcp:1")
        self.assertNotEqual(code, 0)
        self.assertIn("not found", err)
        code, _, err = await self.run_adb("-s", "SER1", "reverse", "tcp:1", "tcp:2")
        self.assertNotEqual(code, 0)
        self.assertIn("refused", err)


if __name__ == "__main__":
    unittest.main(defaultTest="RealClient")
