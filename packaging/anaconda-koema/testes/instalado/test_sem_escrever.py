"""Nothing is written to a file system that was not shut down before the person says yes.

Run as root in a virtual machine or in the container of scripts/build-package.sh: it makes real file systems, in image
files. The tools only the tests use are in the file `pacotes`.
"""
import hashlib
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from blivet.devices import BTRFSVolumeDevice, StorageDevice
from blivet.formats import get_format
from blivet.formats.fs import FS
from blivet.tasks import fsminsize
from pyanaconda.modules.storage import initialization


class NotShutDown(unittest.TestCase):
    """What the installer reads, over images taken while they were mounted and being written."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        for owner, name in ((fsminsize.Ext2FSMinSize, "do_task"), (BTRFSVolumeDevice, "list_subvolumes"),
                            (BTRFSVolumeDevice, "_get_default_subvolume_id"), (FS, "_do_temp_mount")):
            patch = mock.patch.object(owner, name, getattr(owner, name))
            patch.start()
            self.addCleanup(patch.stop)
        with mock.patch.object(initialization, "udev"), mock.patch.object(initialization, "lvm"), \
                mock.patch.object(initialization, "start_service"), \
                mock.patch.object(initialization, "_set_default_label_type"):
            initialization.enable_installer_mode()

    def run_ok(self, *cmd):
        done = subprocess.run(cmd, check=False, capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, "%s: %s" % (cmd, done.stderr))
        return done.stdout.strip()

    def cut(self, kind, kept=False):
        """The loop device of a file system as a power cut leaves it: files just saved, one deleted while open.

        :param kept: with a file of long ago too, from a start that ended well
        """
        whole, cut, top = self.dir + "/whole", self.dir + "/cut", tempfile.mkdtemp(dir=self.dir)
        with open(whole, "wb") as f:
            f.truncate(320 * 1024 ** 2)
        self.run_ok("mkfs." + kind, "-q", whole)
        if kept:
            self.run_ok("mount", "-t", kind, "-o", "loop", whole, top)
            with open(top + "/kept", "w") as f:
                f.write("x")
            self.run_ok("umount", top)
        self.run_ok("mount", "-t", kind, "-o", "loop", whole, top)
        try:
            if kind == "btrfs":
                self.run_ok("btrfs", "subvolume", "create", top + "/@")
                self.run_ok("btrfs", "subvolume", "create", top + "/@home")
            os.sync()
            with open(top + "/deleted", "wb") as deleted:
                deleted.write(b"x" * 100000)
                deleted.flush()
                os.fsync(deleted.fileno())
                os.unlink(top + "/deleted")
                with open(top + "/saved", "wb") as saved:
                    saved.write(b"x" * 100000)
                    saved.flush()
                    os.fsync(saved.fileno())
                shutil.copyfile(whole, cut)
        finally:
            self.run_ok("umount", top)
        loop = self.run_ok("losetup", "--find", "--show", cut)
        self.addCleanup(self.run_ok, "losetup", "-d", loop)
        return loop

    def sum(self, path):
        os.sync()
        with open(path, "rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()

    def test_the_images_are_really_dirty(self):
        for kind in ("ext3", "ext4", "xfs", "btrfs", "f2fs"):
            with self.subTest(kind=kind):
                loop, top = self.cut(kind), tempfile.mkdtemp(dir=self.dir)
                before = self.sum(loop)
                self.run_ok("mount", "-t", kind, "-o", "ro", loop, top)
                self.run_ok("umount", top)
                self.assertNotEqual(self.sum(loop), before)

    def test_is_it_empty(self):
        for kind in ("ext3", "ext4", "xfs", "btrfs", "f2fs"):
            for options in ("", "ro"):
                with self.subTest(kind=kind, options=options):
                    loop = self.cut(kind, kept=True)
                    before = self.sum(loop)
                    fmt = get_format(kind, device=loop, exists=True, mountopts=options)
                    self.assertFalse(fmt.is_empty)
                    self.assertEqual(self.sum(loop), before)
                    self.assertEqual(fmt.mountopts or "", options)

    def test_an_empty_one_is_empty(self):
        for kind in ("ext2", "ext3", "ext4", "xfs", "btrfs", "f2fs"):
            with self.subTest(kind=kind):
                path = self.dir + "/empty"
                with open(path, "wb") as f:
                    f.truncate(320 * 1024 ** 2)
                self.run_ok("mkfs." + kind, "-q", path)
                loop = self.run_ok("losetup", "--find", "--show", path)
                self.addCleanup(self.run_ok, "losetup", "-d", loop)
                self.assertTrue(get_format(kind, device=loop, exists=True).is_empty)

    def test_the_types_without_a_journal_are_read_through_a_read_only_loop(self):
        for kind in ("ext2", "vfat"):
            with self.subTest(kind=kind), mock.patch("blivet.formats.fs.util") as util:
                fmt = get_format(kind, device="/dev/x", exists=True)
                with fmt._do_temp_mount():
                    pass
                self.assertEqual(util.mount.call_args.kwargs["options"].split(",")[-2:], ["loop", "ro"])

    def test_the_subvolumes_of_a_btrfs(self):
        loop = self.cut("btrfs")
        before = self.sum(loop)
        disk = StorageDevice(os.path.basename(loop), exists=True, fmt=get_format("btrfs", device=loop, exists=True))
        with mock.patch.object(BTRFSVolumeDevice, "setup"):
            volume = BTRFSVolumeDevice("volume", parents=[disk], exists=True,
                                       fmt=get_format("btrfs", device=loop, exists=True, mountopts="subvolid=5"))
            self.assertEqual([s.path for s in volume.list_subvolumes()], ["@", "@home"])
            volume._get_default_subvolume_id()
        self.assertEqual(self.sum(loop), before)


if __name__ == "__main__":
    unittest.main()
