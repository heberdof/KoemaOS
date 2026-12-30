#!/usr/bin/env python3
"""Drive one QEMU virtual machine from a script: boot, keys, mouse, screenshots, serial shell, power off.

One state folder per VM (--dir, or $VM_DIR). Everything the VM needs lives in it: disk, UEFI
variables, QMP and serial sockets, serial log, pid. Python standard library only; it can also be
imported (`vm = VM("/some/folder")`) and its methods are the commands below.

  start [--iso F] [--disk F | --overlay BASE | --new-disk 16G] [--bios] [--net isolated|real] [--extra F]
        [--mem MB] [--size WxH]   boot; with no disk option it makes a new 16G disk
  stop                            power off through the guest, else QMP; only the QEMU it started
  status                          prints the pid, or "not running"
  key COMBO...                    ctrl+alt+f2  ret  esc  super+ret  (QEMU key names, joined by +)
  type TEXT [--abnt2]             type text; --abnt2 for a guest with a Brazilian ABNT2 layout
  click X Y [--button right]  drag X1 Y1 X2 Y2  move X Y  wheel up|down [N]   (screenshot pixels)
  shot FILE.png                   screenshot (QMP screendump, png)
  sh COMMAND [--timeout S]        run in the guest's root shell on the serial port; prints the
                                  output and exits with the guest's exit status (124 = timeout)
  wait-for --serial TEXT | --cmd COMMAND [--timeout S]   0 when seen / succeeded, 1 at the deadline
  put HOST GUEST  |  get GUEST HOST   copy a small file (up to 256 KiB) over the serial port, with sha256

Refuses to start while a VirtualBox VM is open (the two do not share the processor well) and refuses any disk, ISO or extra
argument that is not a regular file (no block device, nothing under /dev).
The guest has NO network card unless one is asked for by name: isolated (restricted: nothing beyond the
guest's own router) or real (reaches the network of this machine and the internet).
VM_CPUS in the environment (0-15, or 2,3) keeps the guest on those processors; without it, on any.
ABNT2 typing: letters, digits, space, newline, tab and - = . , / ; : ? work; quotes, backslash, brackets,
|, ~, ^, ` and accents (dead keys) are NOT supported and raise an error.
"""
import argparse, base64, hashlib, json, os, random, re, shlex, signal, socket, stat, subprocess, sys, time

EDK2 = "/usr/share/edk2/x64"
MAX_COPY = 256 * 1024
NICS = {None: "none", "isolated": "user,restrict=on,model=virtio-net-pci", "real": "user,model=virtio-net-pci"}
SHIFTED = dict(zip('~!@#$%^&*()_+{}|:"<>?', "`1234567890-=[]\\;',./"))
KEYS = {" ": "spc", "\n": "ret", "\t": "tab", "-": "minus", "=": "equal", "[": "bracket_left", "]": "bracket_right",
        "\\": "backslash", ";": "semicolon", "'": "apostrophe", "`": "grave_accent", ",": "comma", ".": "dot", "/": "slash"}
# ABNT2 guest, fed US key codes by QEMU: only what was proved on a real ABNT2 guest plus the plain keys.
ABNT2 = {"/": "alt_r+q", "?": "alt_r+w", ";": "slash", ":": "shift+slash"}
ALIAS = {"super": "meta_l", "win": "meta_l", "enter": "ret", "return": "ret", "escape": "esc", "space": "spc", "alt_gr": "alt_r"}
ABNT2_PLAIN = set("-=.,") | {" ", "\n", "\t"}


class VMError(Exception):
    pass


def virtualbox_open():
    return subprocess.run(["pgrep", "-x", "VirtualBoxVM"], capture_output=True).returncode == 0


def regular_file(path, what):
    """Only regular files: a block device (or anything under /dev) could be a real disk."""
    real = os.path.realpath(path)
    if real.startswith("/dev/") or real == "/dev":
        raise VMError(f"{what} {path} is under /dev: pass a regular file, never a device")
    try:
        mode = os.stat(real).st_mode
    except OSError as e:
        raise VMError(f"{what} {path}: {e.strerror}")
    if not stat.S_ISREG(mode):
        raise VMError(f"{what} {path} is not a regular file")
    return real


def key_combo(name):
    parts = name.lower().split("+")
    if not all(re.fullmatch(r"[a-z0-9_]+", p) for p in parts):
        raise VMError(f"bad key name {name!r}: use QEMU key names joined by +, like ctrl+alt+f2")
    return [ALIAS.get(p, p) for p in parts]


def text_to_combos(text, abnt2=False):
    out = []
    for ch in text:
        if abnt2:
            if ch in ABNT2:
                out.append(ABNT2[ch]); continue
            if not (ch.isascii() and ch.isalnum() or ch in ABNT2_PLAIN):
                raise VMError(f"character {ch!r} is not supported on an ABNT2 guest (see --help)")
        shift = False
        if ch in SHIFTED: ch, shift = SHIFTED[ch], True
        elif ch.isascii() and ch.isupper(): ch, shift = ch.lower(), True
        elif not ch.isascii():
            raise VMError(f"character {ch!r} cannot be typed: only ASCII is supported")
        out.append(("shift+" if shift else "") + KEYS.get(ch, ch))
    return out


def clean(text):
    text = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[\]P][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()][A-Z0-9]", "", text)
    return text.replace("\r", "")


def parse_markers(buf, marker):
    """(output, exit status) from serial text holding KMB<marker> ... KME<marker>:<rc>, else None.
    The commands we send write the markers as KMB""<marker>, so the echo of our own line never matches."""
    m = re.search(rf"KMB{marker}\n(.*?)KME{marker}:(\d+)", clean(buf), re.S)
    if not m:
        return None
    lines = [l for l in m.group(1).split("\n") if not re.match(r"\[\s*\d+\.\d+\]", l)]  # kernel printk lines
    return "\n".join(lines).strip("\n"), int(m.group(2))


def pid_is_ours(pid, state):
    """True only if pid is a qemu whose command line names this state folder."""
    try:
        argv = open(f"/proc/{pid}/cmdline", "rb").read().decode(errors="replace").split("\0")
    except OSError:
        return False
    return bool(argv) and os.path.basename(argv[0]) == "qemu-system-x86_64" and f"{state}/qmp.sock" in " ".join(argv)


def png_size(path):
    with open(path, "rb") as f:
        h = f.read(24)
    return int.from_bytes(h[16:20], "big"), int.from_bytes(h[20:24], "big")


class VM:
    def __init__(self, state):
        self.d = os.path.abspath(state)
        self.qmp_path, self.ser_path = f"{self.d}/qmp.sock", f"{self.d}/ser.sock"

    # ---- life
    def pid(self):
        try:
            pid = int(open(f"{self.d}/pid").read())
        except (OSError, ValueError):
            return None
        return pid if pid_is_ours(pid, self.d) else None

    def start(self, iso=None, disk=None, overlay=None, new_disk=None, bios=False, net=None, extra=None,
              mem=4096, size="1280x800"):
        if net not in NICS:
            raise VMError(f"net={net!r}: leave it out for no network card, or give "
                          "'isolated' (no way out of the guest) or 'real' (reaches this machine's network and the internet)")
        if virtualbox_open():
            raise VMError("a VirtualBox VM is open and the two do not share the processor well: close it yourself, then try again")
        if self.pid():
            raise VMError(f"already running (pid {self.pid()}): run `stop` first, or use another state folder")
        avail = int(re.search(r"MemAvailable:\s+(\d+)", open("/proc/meminfo").read()).group(1)) // 1024
        if mem > 4096 or avail < mem + 2048:
            raise VMError(f"--mem {mem} MB needs at most 4096 MB and 2 GB left free (free now: {avail} MB)")
        if sum(x is not None for x in (disk, overlay, new_disk)) > 1:
            raise VMError("give only one of --disk, --overlay, --new-disk")
        iso = regular_file(iso, "ISO") if iso else None
        extra = regular_file(extra, "extra disk") if extra else None
        os.makedirs(self.d, exist_ok=True)
        mine = f"{self.d}/disk.qcow2"
        if disk:
            mine = regular_file(disk, "disk")
        elif os.path.exists(mine) and (overlay or new_disk):
            raise VMError(f"{mine} already exists: delete it or use another state folder")
        elif overlay:  # the base is only ever a read-only backing file
            base = regular_file(overlay, "base disk")
            info = json.loads(subprocess.run(["qemu-img", "info", "--output=json", base], check=True, capture_output=True, text=True).stdout)
            subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-b", base, "-F", info["format"], mine], check=True)
        elif new_disk or not os.path.exists(mine):
            subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", mine, new_disk or "16G"], check=True)
        for p in (self.qmp_path, self.ser_path):
            if os.path.exists(p): os.unlink(p)
        w, h = size.split("x")
        cpus = os.environ.get("VM_CPUS")
        cmd = [*(["taskset", "-c", cpus] if cpus else []), "nice", "-n", "10", "qemu-system-x86_64", "-machine", "q35", "-enable-kvm", "-cpu", "host",
               "-smp", "4", "-m", str(mem), "-display", "none", "-device", f"VGA,xres={w},yres={h}",  # virtio-vga does not come back from suspend
               "-nic", NICS[net],
               "-drive", f"if=none,id=d0,format=qcow2,file={mine}", "-device", "virtio-blk-pci,drive=d0,bootindex=1",
               "-device", "qemu-xhci,id=xhci", "-device", "usb-tablet,bus=xhci.0", "-device", "usb-kbd,bus=xhci.0",
               "-chardev", f"socket,id=ser,path={self.ser_path},server=on,wait=off,logfile={self.d}/serial.log", "-serial", "chardev:ser",
               "-qmp", f"unix:{self.qmp_path},server=on,wait=off", "-pidfile", f"{self.d}/pid", "-no-reboot", "-daemonize"]
        if not bios:
            if not os.path.exists(f"{self.d}/vars.fd"):
                subprocess.run(["cp", f"{EDK2}/OVMF_VARS.4m.fd", f"{self.d}/vars.fd"], check=True)
            cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={EDK2}/OVMF_CODE.4m.fd",
                    "-drive", f"if=pflash,format=raw,file={self.d}/vars.fd"]
        if iso:
            cmd += ["-device", "ahci,id=ahci", "-drive", f"if=none,id=cd0,file={iso},media=cdrom,readonly=on",
                    "-device", "ide-cd,drive=cd0,bus=ahci.0,bootindex=0"]
        if extra:  # read-only, shows up in the guest as one more virtio disk
            cmd += ["-drive", f"if=none,id=x0,format=raw,readonly=on,file={extra}", "-device", "virtio-blk-pci,drive=x0"]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode:
            raise VMError(f"qemu did not start: {r.stderr.strip()}")
        for _ in range(100):
            if os.path.exists(self.qmp_path) and self.pid(): return self.pid()
            time.sleep(0.1)
        raise VMError("qemu started but its QMP socket never appeared")

    def _wait_gone(self, secs):
        end = time.time() + secs
        while time.time() < end:
            if not self.pid(): return True
            time.sleep(0.3)
        return not self.pid()

    def stop(self):
        pid = self.pid()
        if not pid:
            return False
        try:
            self.sh("poweroff", timeout=5)
        except (VMError, OSError):
            pass
        for how in ("guest", "system_powerdown", "quit"):
            if self._wait_gone(25 if how == "guest" else 15): return True
            if how == "guest": try_qmp(self, "system_powerdown")
            elif how == "system_powerdown": try_qmp(self, "quit")
        for sig in (signal.SIGTERM, signal.SIGKILL):  # last resort, by the checked pid only
            if self.pid() == pid: os.kill(pid, sig)
            if self._wait_gone(10): return True
        raise VMError(f"qemu pid {pid} did not exit: kill it by hand")

    # ---- QMP
    def qmp(self, cmd, **args):
        s = socket.socket(socket.AF_UNIX)
        try:
            s.connect(self.qmp_path)
        except OSError:
            raise VMError(f"no QMP socket in {self.d}: the VM is not running (start it first)")
        def call(f, c, a=None):
            f.write(json.dumps({"execute": c, **({"arguments": a} if a else {})}) + "\n"); f.flush()
            while True:
                r = json.loads(f.readline())
                if "return" in r: return r["return"]
                if "error" in r: raise VMError(f"QMP {c}: {r['error']['desc']}")
        try:
            with s, s.makefile("rw") as f:
                f.readline()
                call(f, "qmp_capabilities")
                return call(f, cmd, args or None)
        except (OSError, ValueError) as e:  # a broken pipe, or a line cut short
            raise VMError(f"the VM left in the middle of {cmd}: {e}")

    def key(self, *combos):
        for c in combos:
            self.qmp("send-key", keys=[{"type": "qcode", "data": k} for k in key_combo(c)], **{"hold-time": 80})
            time.sleep(0.12)

    def type(self, text, abnt2=False):
        self.key(*text_to_combos(text, abnt2))

    def shot(self, path):
        path = os.path.abspath(path)
        self.qmp("screendump", filename=path, format="png")
        return png_size(path)

    def _ev(self, *events):
        self.qmp("input-send-event", events=list(events))

    def _btn(self, name, down):
        return {"type": "btn", "data": {"button": name, "down": down}}

    def move(self, x, y):
        w, h = self.screen()
        self._ev({"type": "abs", "data": {"axis": "x", "value": int(x * 32767 / (w - 1))}},
                 {"type": "abs", "data": {"axis": "y", "value": int(y * 32767 / (h - 1))}})

    def screen(self):
        return self.shot(f"{self.d}/.size.png")

    def click(self, x, y, button="left"):
        self.move(x, y); time.sleep(0.15)
        self._ev(self._btn(button, True)); time.sleep(0.1)
        self._ev(self._btn(button, False))

    def drag(self, x1, y1, x2, y2, steps=8):
        self.move(x1, y1); time.sleep(0.2)
        self._ev(self._btn("left", True)); time.sleep(0.2)
        for i in range(1, steps + 1):
            self.move(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps); time.sleep(0.1)
        time.sleep(0.3)
        self._ev(self._btn("left", False))

    def wheel(self, direction, n=1):
        for _ in range(n):
            for down in (True, False): self._ev(self._btn(f"wheel-{direction}", down))
            time.sleep(0.05)

    # ---- serial root shell
    def _serial(self):
        s = socket.socket(socket.AF_UNIX)
        try:
            s.connect(self.ser_path)
        except OSError:
            raise VMError(f"no serial socket in {self.d}: the VM is not running, or this image has no serial console")
        s.settimeout(0.3)
        return s

    @staticmethod
    def _read(s, secs):
        end, out = time.time() + secs, b""
        while time.time() < end:
            try:
                d = s.recv(65536)
                if not d: break
                out += d
            except socket.timeout:
                pass
        return out.decode(errors="replace")

    def sh_status(self, cmd, timeout=60):
        """(output, exit status) of one line run in the guest; status None on timeout."""
        if "\n" in cmd:
            raise VMError("one line only: put several steps with ; or copy a script in with `put`")
        marker = "%08x" % random.getrandbits(32)
        s = self._serial()
        try:
            self._read(s, 0.3)  # what the guest said while nobody listened
            s.sendall(f'\necho KMB""{marker}; {cmd}; echo KME""{marker}:$?\n'.encode())
            buf, end = "", time.time() + timeout
            while time.time() < end:
                buf += self._read(s, 0.3)
                got = parse_markers(buf, marker)
                if got: return got
            return clean(buf), None
        except OSError as e:
            raise VMError(f"the VM left in the middle of a command: {e}")
        finally:
            s.close()

    def sh(self, cmd, timeout=60):
        out, rc = self.sh_status(cmd, timeout)
        if rc is None:
            raise VMError(f"no answer from the guest shell in {timeout}s; last text: {out[-200:]!r}")
        return out, rc

    def wait_for(self, serial=None, cmd=None, timeout=120):
        end = time.time() + timeout
        while time.time() < end:
            if serial:
                try:
                    if serial in clean(open(f"{self.d}/serial.log", errors="replace").read()): return True
                except OSError:
                    pass
            else:
                try:
                    if self.sh_status(cmd, 4)[1] == 0: return True
                except VMError:
                    pass
            time.sleep(1.5)
        return False

    def put(self, host, guest):
        data = open(host, "rb").read()
        if len(data) > MAX_COPY: raise VMError(f"{host}: {len(data)} bytes; only small files (up to {MAX_COPY}) go over the serial port")
        g = shlex.quote(guest)
        self._ok(self.sh(f": > {g}")[1], "create " + guest)
        b = base64.b64encode(data).decode()
        for i in range(0, len(b), 1500):
            self._ok(self.sh(f"echo {b[i:i + 1500]} | base64 -d >> {g}")[1], "write " + guest)
        out, rc = self.sh(f"sha256sum < {g}")
        self._ok(rc, "checksum " + guest)
        if out.split()[0] != hashlib.sha256(data).hexdigest(): raise VMError(f"checksum differs after copying to {guest}")

    def get(self, guest, host):
        g = shlex.quote(guest)
        n, rc = self.sh(f"wc -c < {g}")
        self._ok(rc, "read " + guest)
        if int(n) > MAX_COPY: raise VMError(f"{guest}: {n} bytes; only small files (up to {MAX_COPY}) come over the serial port")
        b64, rc = self.sh(f"base64 -w0 {g}", timeout=120)
        self._ok(rc, "read " + guest)
        data = base64.b64decode(b64)
        sha, rc = self.sh(f"sha256sum < {g}")
        if sha.split()[0] != hashlib.sha256(data).hexdigest(): raise VMError(f"checksum differs after copying {guest}: the serial line was noisy, try again")
        open(host, "wb").write(data)

    @staticmethod
    def _ok(rc, what):
        if rc: raise VMError(f"guest failed to {what} (exit {rc})")


def try_qmp(vm, cmd):
    try:
        vm.qmp(cmd)
    except (VMError, OSError, ValueError):
        pass


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", default=os.environ.get("VM_DIR"), help="state folder of this VM (default $VM_DIR)")
    sub = ap.add_subparsers(dest="verb", required=True, metavar="command")
    def cmd(name, *args, **opts):
        p = sub.add_parser(name)
        for a in args: p.add_argument(a, **({"nargs": "+"} if a in ("combos",) else {}))
        for flag, kw in opts.items(): p.add_argument("--" + flag.replace("_", "-"), **kw)
        return p
    cmd("start", iso={}, disk={}, overlay={}, new_disk={}, extra={}, bios={"action": "store_true"}, net={"choices": ["isolated", "real"]},
        mem={"type": int, "default": 4096}, size={"default": "1280x800"})
    cmd("stop"); cmd("status")
    cmd("key", "combos")
    cmd("type", "text", abnt2={"action": "store_true"})
    cmd("click", "x", "y", button={"default": "left", "choices": ["left", "right", "middle"]})
    cmd("drag", "x1", "y1", "x2", "y2"); cmd("move", "x", "y")
    w = sub.add_parser("wheel"); w.add_argument("direction", choices=["up", "down"]); w.add_argument("n", nargs="?", type=int, default=1)
    cmd("shot", "file")
    cmd("sh", "command", timeout={"type": float, "default": 60})
    cmd("wait-for", serial={}, cmd={}, timeout={"type": float, "default": 120})
    cmd("put", "host", "guest"); cmd("get", "guest", "host")
    a = ap.parse_args(argv)
    if not a.dir:
        ap.error("give the state folder with --dir or $VM_DIR")
    vm = VM(a.dir)
    try:
        c = a.verb
        if c == "start":
            print("pid", vm.start(a.iso, a.disk, a.overlay, a.new_disk, a.bios, a.net, a.extra, a.mem, a.size))
        elif c == "stop": print("stopped" if vm.stop() else "not running")
        elif c == "status": print(vm.pid() or "not running")
        elif c == "key": vm.key(*a.combos)
        elif c == "type": vm.type(a.text, a.abnt2)
        elif c == "click": vm.click(int(a.x), int(a.y), a.button)
        elif c == "drag": vm.drag(*(int(v) for v in (a.x1, a.y1, a.x2, a.y2)))
        elif c == "move": vm.move(int(a.x), int(a.y))
        elif c == "wheel": vm.wheel(a.direction, a.n)
        elif c == "shot": print("%dx%d" % vm.shot(a.file))
        elif c == "sh":
            out, rc = vm.sh_status(a.command, a.timeout)
            print(out)
            return 124 if rc is None else rc
        elif c == "wait-for":
            if bool(a.serial) == bool(a.cmd): ap.error("wait-for needs exactly one of --serial or --cmd")
            return 0 if vm.wait_for(a.serial, a.cmd, a.timeout) else 1
        elif c == "put": vm.put(a.host, a.guest)
        elif c == "get": vm.get(a.guest, a.host)
    except VMError as e:
        print(f"vm-dirigir: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
