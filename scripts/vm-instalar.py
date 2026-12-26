#!/usr/bin/env python3
"""vm-instalar.py ISO DIR [options]

Installs KoemaOS through the graphical installer (the Anaconda Web UI in the Firefox window of the live
session) in a QEMU guest, with nobody touching it, then boots the installed system and checks it.
Exit 0 only if every step and every check passed.

  ISO   the serial live image (koemaos-serial-*.iso): the checks run on its serial console. It is only
        read (attached as a read-only CD). The publication image has no serial console: not covered.
  DIR   state folder of the guest: disk, firmware variables, sockets, log.txt, fotos/ (a picture of
        each page), serial logs. A run starts by deleting the disk, variables and logs of an earlier one.

How it drives the guest: keys and pointer through QMP (scripts/vm-dirigir.py), pictures through QMP
screendump, read with tesseract (OCR) on the host. Nothing is installed on the host, the guest has no
network (-nic user,restrict=on) and nothing is downloaded. The page is NOT touched from inside the
browser: the window is the one the "Install" shortcut opens, started by the same command.
The account form rewrites the user name from the full name while it is typed: every field is cleared
first (ctrl+a, backspace), typed one key at a time, and read back from a picture (the passwords are shown
with the eye button) before the script goes on; a wrong reading repeats the field, up to four times.

The one thing done to the installed system from outside: before the restart, a serial login prompt
(serial-getty on ttyS0) is enabled in the new root so the checks can read exact text. Nothing else.

The serial image comes from scripts/build-iso.sh --serial. Needs qemu, edk2-ovmf, tesseract, python3 with Pillow.
Options: --swap-esperado NOME (default /dev/zram0) and --servico-esperado NOME (default earlyoom) exist
so a check can be made to fail on purpose.
VM_CPUS in the environment (0-15, or 2,3) keeps the guest on those processors; without it, on any.
"""
import argparse, difflib, importlib.util, os, re, signal, subprocess, sys, time, traceback
from PIL import Image, ImageOps

HERE = os.path.dirname(os.path.realpath(__file__))
spec = importlib.util.spec_from_file_location("vd", os.path.join(HERE, "vm-dirigir.py"))
vd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vd)

GREETER = (410, 250, 870, 550)
USER, FULL, PASSWORD = "maria", "Maria Teste", "koemaprova169"
T0 = time.time()
FAILS = []
vm = None
DIR = LOG = FOTOS = None
NFOTO = [0]


# ---------------------------------------------------------------- log and pictures
def log(msg):
    line = "%6.0fs  %s" % (time.time() - T0, msg)
    print(line, flush=True)
    with open(LOG, "a") as f:
        f.write(line + "\n")


def foto(name):
    NFOTO[0] += 1
    path = "%s/%02d-%s.png" % (FOTOS, NFOTO[0], name)
    vm.shot(path)
    return path


def check(desc, ok, detail=""):
    log(("CHECK ok    " if ok else "CHECK FAIL  ") + desc + (" [%s]" % detail if detail else ""))
    if not ok:
        FAILS.append(desc)
    return ok


class Stop(Exception):
    pass


def need(desc, ok, detail=""):
    if not check(desc, ok, detail):
        raise Stop(desc)


# ---------------------------------------------------------------- reading the screen
def norm(s):
    """Lower case, ASCII, letters and digits only; l, i, | read as 1 and 0 as o (what the OCR mixes up)."""
    s = re.sub(r"[^a-z0-9|]", "", _ascii(s.lower()))
    return s.translate({ord("l"): "1", ord("|"): "1", ord("i"): "1", ord("0"): "o"})


def _ascii(s):
    import unicodedata
    return unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()


def ocr(img, psm="11", scale=2):
    """Text of a PIL image, light and dark polarity both, upscaled."""
    out = []
    g = img.convert("L")
    for inv in (False, True):
        im = ImageOps.invert(g) if inv else g
        im = im.resize((im.width * scale, im.height * scale), Image.LANCZOS)
        tmp = "%s/.ocr.png" % DIR
        im.save(tmp)
        out.append(subprocess.run(["tesseract", tmp, "-", "--psm", psm], capture_output=True, text=True).stdout)
    return " ".join(out)


def has(text, needle):
    """needle in text, ignoring accents, case, spaces and small OCR slips."""
    t, n = norm(text), norm(needle)
    if n in t:
        return True
    return any(difflib.SequenceMatcher(None, t[i:i + len(n)], n).ratio() >= 0.85 for i in range(0, max(1, len(t) - len(n) + 1), 1))


def screen_text(name=None, region=None):
    """OCR of the screen; region (x0, y0, x1, y1) for a dialog over the wallpaper (the busy picture hides its text)."""
    path = "%s/.tela.png" % DIR
    vm.shot(path)
    im = Image.open(path)
    t = ocr(im.crop(region), scale=3) if region else ocr(im)
    if name:
        vm.shot("%s/%02d-%s.png" % (FOTOS, NFOTO[0] + 1, name))
        NFOTO[0] += 1
    return t


def wait_text(desc, *needles, timeout=60, any_of=False, shot=None, region=None):
    end = time.time() + timeout
    t = ""
    while time.time() < end:
        t = screen_text(region=region)
        found = [has(t, n) for n in needles]
        if (any(found) if any_of else all(found)):
            if shot:
                foto(shot)
            return t
        time.sleep(1.5)
    foto("falha-" + shot if shot else "falha")
    raise Stop("timeout waiting for the screen: " + desc)


def is_btn(p):
    return p[2] > 200 and p[0] < 150 and p[1] > 150


def primary_button(y0=665, y1=745, x0=250, x1=1240, minrows=25):
    """(x, y, width) of the widest light-blue button in a band of the screen, or None (it is grey while disabled)."""
    path = "%s/.tela.png" % DIR
    vm.shot(path)
    px = Image.open(path).convert("RGB").load()
    cols = [x for x in range(x0, x1) if sum(1 for y in range(y0, y1) if is_btn(px[x, y])) >= minrows]
    groups = []
    for x in cols:
        if groups and x - groups[-1][-1] <= 3:
            groups[-1].append(x)
        else:
            groups.append([x])
    if not groups:
        return None
    g = max(groups, key=len)
    if len(g) < 40:
        return None
    ys = [y for y in range(y0, y1) if any(is_btn(px[x, y]) for x in range(g[0] + 20, g[0] + 40))]
    return (g[0] + g[-1]) // 2, (min(ys) + max(ys)) // 2, len(g)


def button_text(b):
    path = "%s/.tela.png" % DIR
    im = Image.open(path).convert("L").crop((b[0] - b[2] // 2 + 4, b[1] - 14, b[0] + b[2] // 2 - 4, b[1] + 14))
    im = im.point(lambda p: 255 if p > 110 else 0)
    im = im.resize((im.width * 3, im.height * 3))
    im.save("%s/.btn.png" % DIR)
    return subprocess.run(["tesseract", "%s/.btn.png" % DIR, "-", "--psm", "7"], capture_output=True, text=True).stdout.strip()


def next_page(desc, expect_button=None):
    """Click the enabled primary button of the footer; waits until it is enabled (account form)."""
    end = time.time() + 60
    b = None
    while time.time() < end:
        b = primary_button()
        if b:
            break
        time.sleep(1)
    need(desc + ": the primary button is enabled", b is not None)
    if expect_button:
        txt = button_text(b)
        need(desc + ": the button says %r" % expect_button, has(txt, expect_button), txt)
    vm.click(b[0], b[1])
    vm.move(1100, 560)
    time.sleep(2)


def box_checked(label_text_pos):
    """True if the checkbox just left of a label is filled blue."""
    path = "%s/.tela.png" % DIR
    vm.shot(path)
    px = Image.open(path).convert("RGB").load()
    x, y = label_text_pos
    return sum(1 for dx in range(-6, 7) for dy in range(-6, 7) if is_btn(px[x + dx, y + dy])) > 30


def locate(word):
    """(x, y) of the left edge / centre line of a word on the screen (OCR boxes), or None."""
    path = "%s/.tela.png" % DIR
    vm.shot(path)
    g = Image.open(path).convert("L")
    for inv in (True, False):
        im = ImageOps.invert(g) if inv else g
        im = im.resize((im.width * 2, im.height * 2), Image.LANCZOS)
        im.save("%s/.loc.png" % DIR)
        r = subprocess.run(["tesseract", "%s/.loc.png" % DIR, "-", "--psm", "11", "tsv"], capture_output=True, text=True).stdout
        for line in r.splitlines()[1:]:
            f = line.split("\t")
            if len(f) == 12 and f[11].strip() and norm(word) in norm(f[11]):
                return int(f[6]) // 2, int(f[7]) // 2 + int(f[9]) // 4
    return None


# ---------------------------------------------------------------- the account form
def field_text(y, x0=480, x1=760):
    path = "%s/.tela.png" % DIR
    vm.shot(path)
    crop = Image.open(path).crop((x0, y - 15, x1, y + 15))
    g = ImageOps.invert(crop.convert("L"))
    g = g.resize((g.width * 3, g.height * 3), Image.LANCZOS)
    g.save("%s/.campo.png" % DIR)
    return subprocess.run(["tesseract", "%s/.campo.png" % DIR, "-", "--psm", "7"], capture_output=True, text=True).stdout.strip()


def fill(label, y, text):
    for attempt in range(1, 5):
        vm.click(645, y)
        time.sleep(0.5)
        vm.key("ctrl+a")
        time.sleep(0.2)
        vm.key("backspace")
        time.sleep(0.5)
        for ch in text:
            vm.type(ch, abnt2=True)
            time.sleep(0.4)  # slow: faster than this lost and doubled letters in the guest
        time.sleep(1.5)
        got = field_text(y)
        if norm(got) == norm(text):
            log("field %s ok at attempt %d: %r" % (label, attempt, got))
            return
        log("field %s read %r, wanted %r: again" % (label, got, text))
    raise Stop("field %s never read back as %r" % (label, text))


# ---------------------------------------------------------------- the guest
def guest(cmd, timeout=60):
    out, rc = vm.sh_status(cmd, timeout)
    if rc is None:
        raise Stop("no answer from the guest for: " + cmd)
    return out, rc


def stop_vm():
    try:
        if vm and vm.pid():
            vm.stop()
    except Exception as e:
        log("stopping the guest failed: %s" % e)


def wait_gone(secs):
    end = time.time() + secs
    while time.time() < end:
        if not vm.pid():
            return True
        time.sleep(2)
    return False


def serial_text():
    try:
        return vd.clean(open(DIR + "/serial.log", errors="replace").read())
    except OSError:
        return ""


def serial_send(text):
    s = vm._serial()
    try:
        for ch in text:  # one byte at a time: sent in one piece, the login prompt took the password wrong
            s.sendall(ch.encode())
            time.sleep(0.15)
    except OSError as e:
        raise vd.VMError(f"the VM left while it was being typed to: {e}")
    finally:
        s.close()


def serial_wait(pattern, timeout, since=0):
    end = time.time() + timeout
    while time.time() < end:
        m = re.search(pattern, serial_text()[since:], re.I)
        if m:
            return True
        time.sleep(1)
    return False


def parar_limpo():
    """Told to stop, or with its terminal closed: leave through every `finally`, so that no guest stays on."""
    def parar(*_):
        for s in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            signal.signal(s, signal.SIG_IGN)  # a second one must not cut the cleaning short
        sys.exit(1)
    for s in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(s, parar)


# ---------------------------------------------------------------- the run
def main():
    global vm, DIR, LOG, FOTOS
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("iso")
    ap.add_argument("dir")
    ap.add_argument("--swap-esperado", default="/dev/zram0")
    ap.add_argument("--servico-esperado", default="earlyoom")
    a = ap.parse_args()
    DIR = os.path.abspath(a.dir)
    os.makedirs(DIR + "/fotos", exist_ok=True)
    FOTOS, LOG = DIR + "/fotos", DIR + "/log.txt"
    for f in ("disk.qcow2", "vars.fd", "serial.log", "serial-vivo.log", "log.txt", "qmp.sock", "ser.sock", "pid"):
        if os.path.exists("%s/%s" % (DIR, f)):
            os.unlink("%s/%s" % (DIR, f))
    for f in os.listdir(FOTOS):
        if f.endswith(".png"):
            os.unlink("%s/%s" % (FOTOS, f))
    if not os.path.isfile(a.iso):
        sys.exit("no such image: " + a.iso)
    for p in ("VBoxHeadless", "VirtualBoxVM"):
        if subprocess.run(["pgrep", "-x", p], capture_output=True).returncode == 0:
            sys.exit("a VirtualBox machine is open: the two do not share the processor well, wait")
    vm = vd.VM(DIR)
    try:
        run(a)
    except Stop as e:
        log("STOPPED: %s" % e)
        if str(e) not in FAILS:
            FAILS.append(str(e))
    except Exception:
        log("EXCEPTION:\n" + traceback.format_exc())
        FAILS.append("exception")
    finally:
        stop_vm()
    log("%d failure(s) in %.0f s: %s" % (len(FAILS), time.time() - T0, "; ".join(FAILS) or "none"))
    log("RESULT: " + ("PASS" if not FAILS else "FAIL"))
    return 1 if FAILS else 0


def run(a):
    log("start: live image, empty 24 GiB disk, UEFI, no network")
    vm.start(iso=a.iso, new_disk="24G", mem=4096)
    need("the live system answers on the serial console", vm.wait_for(cmd="true", timeout=240))
    # the desktop of the live session is up when the compositor of the live user runs
    need("the live session started", vm.wait_for(cmd="pgrep -u liveuser -f koema-shell > /dev/null", timeout=120))
    time.sleep(5)
    foto("vivo")

    # the same command the "Install KoemaOS" shortcut runs, as the live user, in that user's session
    guest('U=$(id -nu 1000); (setsid runuser -u $U -- env XDG_RUNTIME_DIR=/run/user/1000 '
          'DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus koemaos-instalar > /tmp/ki.log 2>&1 < /dev/null &); sleep 1')
    need("the installer is ready (backend_ready)", vm.wait_for(cmd="test -e /run/anaconda/backend_ready", timeout=240))

    # 1 welcome
    wait_text("welcome page", "Bem-vindo", "Idioma", timeout=90, shot="boas-vindas")
    next_page("welcome")
    # 2 date and time
    wait_text("date and time page", "Fuso horario", timeout=40, shot="data-e-hora")
    next_page("date and time")
    # 3 method: the whole disk
    t = wait_text("method page", "Como voce gostaria de instalar", timeout=40, shot="metodo")
    need("method: 'Usar todo o disco' offered", has(t, "Usar todo o disco"))
    need("method: the guest disk is the destination", has(t, "vda"))
    next_page("method")
    # 4 storage: no encryption
    wait_text("storage page", "Criptografia", "Criptografar meus dados", timeout=40, shot="armazenamento")
    pos = locate("Criptografar")
    need("storage: found the encryption box", pos is not None)
    need("storage: encryption is off", not box_checked((pos[0] - 15, pos[1])))
    next_page("storage")
    # 5 account
    wait_text("account page", "Criar conta", "Nome completo", timeout=40)
    fill("full name", 332, FULL)
    fill("user name", 393, USER)
    # show both passphrases first (eye buttons): a masked field cannot be read back from a picture
    vm.click(793, 463)
    time.sleep(0.5)
    vm.click(793, 546)
    time.sleep(1)
    fill("passphrase", 463, PASSWORD)
    fill("confirmation", 546, PASSWORD)
    vm.move(1100, 560)
    time.sleep(1)
    need("account: user name still %r" % USER, norm(field_text(393)) == norm(USER))
    foto("conta")
    next_page("account")
    # 6 review
    t = wait_text("review page", "Revisar e instalar", "Sera criado", timeout=40, shot="revisao")
    need("review: nothing is erased on the empty disk", has(t, "Sera apagado") and has(t, "nada"))
    vm.move(800, 450)
    vm.wheel("down", 10)
    time.sleep(1.5)
    t2 = screen_text()
    foto("revisao-rolada")
    need("review: language Portugues (Brasil)", has(t + t2, "Portugues (Brasil)"))
    need("review: account %s (%s)" % (FULL, USER), has(t2, "%s (%s)" % (FULL, USER)))
    need("review: whole disk", has(t2, "Usar todo o disco"))
    need("review: btrfs", has(t2, "btrfs"))
    next_page("review", expect_button="instalar")
    time.sleep(3)
    t = screen_text()
    need("no confirmation question on an empty disk", not has(t, "Continuar com a instalacao"))

    # installing
    log("installing...")
    end, last, shots = time.time() + 1500, 0, 0
    while time.time() < end:
        t = screen_text()
        if has(t, "Instalado com sucesso"):
            break
        if time.time() - last > 90:
            last = time.time()
            m = re.search(r"(\d+)\s?%", t)
            log("installing: %s" % (m.group(0) if m else "(no percentage on screen)"))
            if shots < 4:
                foto("instalando")
                shots += 1
        time.sleep(10)
    else:
        foto("falha-instalando")
        raise Stop("the installation did not finish in 25 minutes")
    foto("instalado")
    log("installed with success on screen")
    out, _ = guest("grep -hcE ' (ERR|CRT) ' /tmp/anaconda.log 2>/dev/null; true", 30)
    log("lines ERR/CRT in the installer log: %s" % out.strip())

    # the only change from outside: a serial login prompt in the new root
    out, rc = guest("findmnt -rn /mnt/sysimage > /dev/null && ln -sf /usr/lib/systemd/system/serial-getty@.service "
                    "/mnt/sysimage/etc/systemd/system/getty.target.wants/serial-getty@ttyS0.service && echo done", 30)
    need("serial login prompt enabled in the new root", rc == 0 and "done" in out, out.strip())
    open(DIR + "/serial-vivo.log", "w").write(serial_text())

    # restart (the guest never reboots by itself: -no-reboot, QEMU leaves)
    b = reboot_button()
    need("the Reiniciar button is on screen", b is not None)
    vm.click(*b)
    need("the guest restarted (QEMU left)", wait_gone(300))
    log("restarted; booting the installed system from the disk, without the image")
    vm.start(mem=4096)

    # boot
    need("the installed system reaches its login prompt on the serial console",
         serial_wait(r"login:", 300), "")
    t = wait_text("login screen of the installed system", "Entrar", "Usuario", timeout=120, shot="entrada", region=GREETER)
    # check: the account, over the serial console, before the graphical login
    logged = False
    for attempt in range(1, 4):
        mark = len(serial_text())
        time.sleep(2)
        serial_send(USER + "\r")
        need("serial: password asked", serial_wait(r"(senha|password):", 30, mark))
        time.sleep(2)  # login drops what arrives before it turns the echo off
        serial_send(PASSWORD + "\r")
        time.sleep(6)
        serial_send("exec bash --norc --noprofile\n")
        if vm.wait_for(cmd="test \"$(id -un)\" = %s" % USER, timeout=30):
            logged = True
            break
        log("serial login attempt %d did not give a shell" % attempt)
        serial_send("\n")
    need("serial: login as %s works" % USER, logged)

    out, rc = guest("getent passwd %s" % USER)
    check("the user exists", rc == 0 and out.startswith(USER + ":"), out.strip())
    out, rc = guest("id -nG %s" % USER)
    check("the user is in wheel (administrator)", "wheel" in out.split(), out.strip())
    out, rc = guest("swapon --show")
    check("swapon --show lists %s" % a.swap_esperado, a.swap_esperado in out.split(), out.replace("\n", " | "))
    out, rc = guest("systemctl is-active %s" % a.servico_esperado)
    check("systemctl is-active %s says active" % a.servico_esperado, out.strip() == "active", out.strip())
    out, rc = guest("findmnt -no FSTYPE /")
    check("root is btrfs", out.strip() == "btrfs", out.strip())
    out, rc = guest("readlink /etc/localtime")
    check("time zone America/Sao_Paulo", out.strip().endswith("America/Sao_Paulo"), out.strip())
    out, rc = guest("systemctl is-active greetd")
    check("greetd (the login screen) is active", out.strip() == "active", out.strip())

    # the graphical session: login on the login screen, by keys
    for attempt in range(1, 5):
        vm.click(640, 386)
        time.sleep(0.5)
        vm.key("ctrl+a")
        time.sleep(0.2)
        vm.key("backspace")
        time.sleep(0.4)
        for ch in USER:
            vm.type(ch, abnt2=True)
            time.sleep(0.4)
        time.sleep(1)
        got = field_text(386, 440, 840).rstrip("| ")  # the text cursor reads as |
        if norm(got) == norm(USER):
            break
        log("login screen: user field read %r, again" % got)
    else:
        foto("falha-entrada")
        raise Stop("login screen: the user name never read back")
    vm.key("ret")
    wait_text("password step of the login screen ", "Senha", timeout=30, region=GREETER)
    for ch in PASSWORD:
        vm.type(ch, abnt2=True)
        time.sleep(0.4)
    vm.key("ret")
    end = time.time() + 120
    ok = False
    while time.time() < end and not ok:
        out, rc = guest("loginctl list-sessions --no-legend | awk '$3==\"%s\"{print $1}' | while read s; do "
                        "loginctl show-session $s -p Type -p Service -p State; done; pgrep -u %s -f koema-comp > /dev/null && echo COMP" % (USER, USER))
        ok = ("Service=greetd" in out or "Type=wayland" in out) and "COMP" in out
        time.sleep(3)
    check("graphical session of %s started (opened by the login screen, compositor running)" % USER, ok, out.replace("\n", " "))
    try:
        wait_text("the desktop: the top panel with the weather", "Clima", timeout=90, region=(490, 8, 790, 50))
        desktop = True
    except Stop:
        desktop = False
    foto("sessao")
    check("the desktop is on screen (top panel shown, login screen gone)",
          desktop and not has(screen_text(region=GREETER), "Usuario"))


def reboot_button():
    """Centre of the light-blue 'Reiniciar' button of the final page."""
    b = primary_button(300, 700, 300, 1000, 25)
    return (b[0], b[1]) if b else None


if __name__ == "__main__":
    parar_limpo()
    sys.exit(main())
