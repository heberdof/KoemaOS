# The hardware clock (GPL-3.0-or-later). The live system's clock is not set again from it when it is in UTC: hwclock
# waits for a clock tick (up to 10 s on some machines) and the installer's page waits for it. Beside Windows it is in
# local time, unless another Linux of this computer keeps it in UTC; looking for that Linux writes to no disk.
import hashlib
import os
import shutil
import signal
import subprocess
import tempfile
import threading
import time
import unittest
from types import SimpleNamespace
from unittest import mock

from pyanaconda import timezone
from pyanaconda.modules.storage.bootloader.bootloader import BootloaderModule
from pyanaconda.modules.storage.devicetree import root
from pyanaconda.modules.storage.installation import CreateStorageLayoutTask


class SystemClock(unittest.TestCase):
    def run_time_initialize(self, windows, linux=False):
        proxy = mock.Mock(IsUTC=False)  # not decided yet: the installer looks for Windows
        storage = mock.Mock()
        storage.get_proxy.return_value.DetectWindows.return_value = windows
        storage.get_proxy.return_value.DetectLinux.return_value = linux
        with mock.patch.object(timezone, "execWithRedirect") as run, \
                mock.patch.object(timezone, "_enforce_buildstamp_clock_floor") as floor, \
                mock.patch.object(timezone.thread_manager, "wait"), \
                mock.patch.object(timezone, "STORAGE", storage):
            timezone.time_initialize(proxy)
        return proxy, run, floor

    def test_a_clock_in_utc_is_not_waited_for(self):
        proxy, run, floor = self.run_time_initialize(windows=False)
        self.assertTrue(proxy.IsUTC)
        run.assert_not_called()
        floor.assert_called_once()  # the floor of the build date stays

    def test_windows_alone_keeps_local_time(self):
        proxy, run, floor = self.run_time_initialize(windows=True)
        self.assertFalse(proxy.IsUTC)
        run.assert_called_once_with("hwclock", ["--hctosys", "--localtime"])
        floor.assert_called_once()

    def test_windows_and_another_linux_keep_utc(self):
        proxy, run, floor = self.run_time_initialize(windows=True, linux=True)
        self.assertTrue(proxy.IsUTC)
        run.assert_not_called()
        floor.assert_called_once()


def loops_available():
    return os.geteuid() == 0 and subprocess.run(["losetup", "-f"], capture_output=True).returncode == 0


@unittest.skipUnless(loops_available(), "needs root and a loop device (the privileged container)")
class AnotherLinux(unittest.TestCase):
    """DetectLinux over real file systems, in image files."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def run_ok(self, *cmd):
        done = subprocess.run(cmd, check=False, capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, "%s: %s" % (cmd, done.stderr))

    def tree(self, system=None, adjtime=None):
        """A folder with a system in its subfolder `system`, or with plain data when that is None."""
        top = tempfile.mkdtemp(dir=self.dir)
        if system is None:
            os.makedirs(top + "/cache/etc")
            return top
        etc = os.path.join(top, system, "etc")
        os.makedirs(etc)
        with open(etc + "/os-release", "w") as f:
            f.write("NAME=Vizinho\n")
        if adjtime:
            with open(etc + "/adjtime", "w") as f:
                f.write("0.0 0 0.0\n0\n%s\n" % adjtime)
        return top

    def image(self, kind, source):
        path = tempfile.mktemp(dir=self.dir)
        with open(path, "wb") as f:
            f.truncate(320 * 1024 ** 2)
        if kind == "ext4":
            self.run_ok("mkfs.ext4", "-q", "-d", source, path)
        elif kind == "btrfs":
            self.run_ok("mkfs.btrfs", "-q", "--rootdir", source, path)
        else:
            self.run_ok("mkfs." + kind, "-q", path)
            self.mounted(kind, path, lambda top: shutil.copytree(source, top, dirs_exist_ok=True))
        return path

    def mounted(self, kind, image, do):
        # the type is said: left to guess, mount may take that of the image the loop device had before
        top = tempfile.mkdtemp(dir=self.dir)
        self.run_ok("mount", "-t", kind, "-o", "loop", image, top)
        try:
            return do(top)
        finally:
            self.run_ok("umount", top)

    def device(self, kind, path, bus="", type="partition", status=True):
        return SimpleNamespace(name="p", path=path, type=type, status=status, protected=False,
                               disks=[SimpleNamespace(bus=bus)], format=SimpleNamespace(type=kind, exists=True))

    def detect(self, *args, **kwargs):
        module = BootloaderModule()
        storage = SimpleNamespace(devices=[self.device(*args, **kwargs)])
        with mock.patch.object(BootloaderModule, "storage", new_callable=mock.PropertyMock, return_value=storage):
            return module.detect_linux()

    def test_a_system_in_ext4(self):
        self.assertTrue(self.detect("ext4", self.image("ext4", self.tree("."))))

    def test_a_system_in_xfs_and_f2fs(self):
        for kind in ("xfs", "f2fs"):
            with self.subTest(kind=kind):
                self.assertTrue(self.detect(kind, self.image(kind, self.tree("."))))

    def test_a_system_at_the_top_of_a_btrfs(self):
        self.assertTrue(self.detect("btrfs", self.image("btrfs", self.tree("."))))

    def test_a_system_in_a_btrfs_subvolume(self):
        path = self.image("btrfs", self.tree())

        def subvolume(top):
            self.run_ok("btrfs", "subvolume", "create", top + "/@")
            shutil.copytree(self.tree("."), top + "/@", dirs_exist_ok=True)

        self.mounted("btrfs", path, subvolume)
        self.assertTrue(self.detect("btrfs", path))

    def test_a_system_in_the_default_btrfs_subvolume(self):
        path = self.image("btrfs", self.tree())

        def snapshot(top):  # openSUSE: @/.snapshots/1/snapshot is the default one
            deep = top + "/@/.snapshots/1/snapshot"
            self.run_ok("btrfs", "subvolume", "create", top + "/@")
            os.makedirs(os.path.dirname(deep))
            self.run_ok("btrfs", "subvolume", "create", deep)
            shutil.copytree(self.tree("."), deep, dirs_exist_ok=True)
            self.run_ok("btrfs", "subvolume", "set-default", deep)

        self.mounted("btrfs", path, snapshot)
        self.assertTrue(self.detect("btrfs", path))

    def test_a_partition_without_a_system_does_not_count(self):
        for kind in ("ext4", "xfs", "btrfs", "f2fs"):
            with self.subTest(kind=kind):
                self.assertFalse(self.detect(kind, self.image(kind, self.tree())))

    def test_a_system_that_keeps_local_time_does_not_count(self):
        self.assertFalse(self.detect("ext4", self.image("ext4", self.tree(".", adjtime="LOCAL"))))
        self.assertTrue(self.detect("ext4", self.image("ext4", self.tree(".", adjtime="UTC"))))

    def test_a_system_on_a_usb_disk_does_not_count(self):
        self.assertFalse(self.detect("ext4", self.image("ext4", self.tree(".")), bus="USB"))

    def test_what_cannot_be_read_does_not_count(self):
        broken = tempfile.mktemp(dir=self.dir)
        with open(broken, "wb") as f:
            f.truncate(1024 ** 2)
        self.assertFalse(self.detect("ext4", broken))
        self.assertFalse(self.detect("ext4", self.dir + "/not-there"))
        self.assertFalse(self.detect("luks", broken))

    def commands(self, **scripts):
        """Stand-ins for commands, found before the real ones."""
        folder = tempfile.mkdtemp(dir=self.dir)
        for name, script in scripts.items():
            with open(os.path.join(folder, name), "w") as f:
                f.write("#!/bin/sh\n" + script)
            os.chmod(os.path.join(folder, name), 0o755)
        return mock.patch.dict(os.environ, PATH=folder + ":" + os.environ["PATH"])

    def test_a_failed_unmount_deletes_nothing_and_stops_nothing(self):
        said = self.dir + "/said"
        self.addCleanup(lambda: [subprocess.run(["umount", top], check=True) for top in open(said).read().split()])
        with self.commands(umount='for top; do :; done; echo "$top" >> %s; exit 32\n' % said):
            self.assertTrue(self.detect("ext4", self.image("ext4", self.tree("."))))
        top = open(said).read().split()[0]
        self.assertTrue(os.path.exists(top + "/etc/os-release"))

    def test_a_mount_that_fails_after_mounting_deletes_nothing(self):
        said = self.dir + "/said"
        with self.commands(mount='for top; do :; done; echo "$top" > %s; echo theirs > "$top/theirs"; exit 32\n' % said):
            self.assertFalse(self.detect("ext4", self.dir + "/p"))
        top = open(said).read().strip()
        self.addCleanup(shutil.rmtree, top)
        self.assertTrue(os.path.exists(top + "/theirs"))

    def test_a_disk_that_does_not_answer_means_local_time(self):
        begin = time.monotonic()
        with self.commands(mount="exec sleep 12\n"), mock.patch.object(root, "LOOK_SECONDS", 1, create=True):
            self.assertFalse(self.detect("ext4", self.dir + "/p"))
        self.assertLess(time.monotonic() - begin, 6)

    def test_nothing_more_is_mounted_after_the_time_limit(self):
        said = self.dir + "/said"
        real = shutil.which("mount")
        for kind in ("ext4", "btrfs"):  # a btrfs has two ways to be mounted: neither the second one
            open(said, "w").close()
            slow, healthy = self.image(kind, self.tree()), self.image("ext4", self.tree("."))
            script = 'echo "$*" >> %s; case "$*" in *%s*) sleep 3;; esac; exec %s "$@"\n' % (said, slow, real)
            with self.subTest(kind=kind), self.commands(mount=script), mock.patch.object(root, "LOOK_SECONDS", 1):
                self.assertFalse(root.has_linux_in_utc([self.device(kind, slow), self.device("ext4", healthy)]))
                for thread in threading.enumerate():
                    if thread.name == "KoemaLookForLinux":
                        thread.join(20)
                with open(said) as f:
                    self.assertEqual([line for line in f if slow not in line], [])
                    f.seek(0)
                    self.assertEqual(len(f.readlines()), 1)
                self.assertNothingMounted()

    def test_the_partitions_wait_for_a_late_mount(self):
        path = self.image("ext4", self.tree())
        seen = []

        def look_at_the_mounts(*_args, **_kwargs):
            with open("/proc/mounts") as f:
                seen.append([line for line in f if "koema-linux-" in line])
            seen.append([thread.name for thread in threading.enumerate() if thread.name == "KoemaLookForLinux"])

        script = '%s "$@"; sleep 3\n' % shutil.which("mount")  # mounted, and not yet back
        with self.commands(mount=script), mock.patch.object(root, "LOOK_SECONDS", 1):
            self.assertFalse(self.detect("ext4", path))
            with mock.patch.object(CreateStorageLayoutTask, "_turn_on_filesystems", side_effect=look_at_the_mounts):
                CreateStorageLayoutTask(mock.Mock()).run()
        self.assertEqual(seen, [[], []])

    def test_the_partitions_do_not_wait_for_ever(self):
        def hung(*_args):
            raise AssertionError("the installation waits for a look that never ends")

        answered = threading.Event()
        self.addCleanup(answered.set)
        threading.Thread(target=answered.wait, name="KoemaLookForLinux", daemon=True).start()
        self.addCleanup(signal.signal, signal.SIGALRM, signal.signal(signal.SIGALRM, hung))
        self.addCleanup(signal.alarm, 0)
        signal.alarm(20)
        with mock.patch.object(CreateStorageLayoutTask, "_turn_on_filesystems") as partitions:
            CreateStorageLayoutTask(mock.Mock()).run()
        partitions.assert_called_once()

    def assertNothingMounted(self):
        with open("/proc/mounts") as f:
            self.assertEqual([line for line in f if "koema-linux-" in line], [])

    def test_an_adjtime_that_is_a_folder_leaves_nothing_mounted(self):
        self.addCleanup(lambda: [subprocess.run(["umount", line.split()[1]], check=True)
                                 for line in open("/proc/mounts") if "koema-linux-" in line])
        self.assertFalse(self.with_adjtime(os.mkdir))
        self.assertNothingMounted()

    def test_the_log_says_why(self):
        for name in ("mount", "umount"):
            script = "echo 'the reason of %s' >&2; exit 32\n" % name
            with self.subTest(name), self.commands(**{name: script}), mock.patch.object(root, "log") as log:
                self.detect("ext4", self.image("ext4", self.tree(".")))
                self.assertIn("the reason of " + name, str(log.warning.call_args_list))
                for line in open("/proc/mounts").readlines():
                    if "koema-linux-" in line:
                        self.addCleanup(subprocess.run, ["umount", line.split()[1]], check=True)

    def with_adjtime(self, make):
        top = self.tree(".")
        make(top + "/etc/adjtime")
        return self.detect("ext4", self.image("ext4", top))

    def test_a_damaged_adjtime_stops_nothing(self):
        def bad_bytes(path):
            with open(path, "wb") as f:
                f.write(b"0.0 0 0.0\n0\n\xff\xfe\n")

        self.assertTrue(self.with_adjtime(bad_bytes))  # only LOCAL is local time, as for hwclock

    def test_an_adjtime_that_is_not_a_file_is_not_waited_for(self):
        def hung(*_args):
            raise AssertionError("the FIFO hangs it")

        self.addCleanup(signal.signal, signal.SIGALRM, signal.signal(signal.SIGALRM, hung))
        self.addCleanup(signal.alarm, 0)
        signal.alarm(10)
        begin = time.monotonic()
        self.assertFalse(self.with_adjtime(os.mkfifo))
        self.assertLess(time.monotonic() - begin, 5)
        self.assertFalse(self.with_adjtime(lambda path: os.symlink("/etc/adjtime", path)))

    def test_a_link_does_not_lead_out_of_the_partition(self):
        self.assertTrue(os.path.exists("/etc/os-release"))
        top = tempfile.mkdtemp(dir=self.dir)
        os.symlink("/etc", top + "/etc")
        os.symlink("/usr", top + "/usr")
        self.assertFalse(self.detect("ext4", self.image("ext4", top)))

    def test_looking_writes_nothing_to_a_system_that_was_not_shut_down(self):
        for kind in ("ext4", "xfs", "btrfs", "f2fs"):
            with self.subTest(kind=kind):
                path = self.image(kind, self.tree("."))
                cut = path + ".cut"

                def power_cut(top):
                    with open(top + "/deleted-while-open", "w+") as orphan, open(top + "/new", "w") as new:
                        orphan.write("x" * 100000)
                        os.sync()
                        os.unlink(orphan.name)
                        new.write("y" * 100000)
                        new.flush()
                        os.fsync(new.fileno())
                        shutil.copyfile(path, cut)

                self.mounted(kind, path, power_cut)
                before = self.sum(cut)
                self.assertTrue(self.detect(kind, cut))
                self.assertEqual(self.sum(cut), before)
                # and the image was one that a plain read-only mount writes to, or the test above proves nothing
                self.plain_read_only(kind, cut)
                self.assertNotEqual(self.sum(cut), before)

    def plain_read_only(self, kind, image):
        loop = subprocess.run(["losetup", "-f", "--show", image], check=True, capture_output=True, text=True).stdout.strip()
        top = tempfile.mkdtemp(dir=self.dir)
        try:
            self.run_ok("mount", "-t", kind, "-o", "ro", loop, top)
            self.run_ok("umount", top)
        finally:
            self.run_ok("losetup", "-d", loop)

    def sum(self, path):
        with open(path, "rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()


if __name__ == "__main__":
    unittest.main()
