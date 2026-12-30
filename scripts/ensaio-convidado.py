#!/usr/bin/env python3
"""The guest part of the update rehearsal. scripts/ensaio-atualizacao.sh calls it; its header is the manual.

  ensaio-convidado.py --pasta DIR --volta DIR --iso FILE --soma-iso SHA256 --ganchos LIST (--repo DIR | --publico)

Exit 0 only if every check of both layers passed, 1 if one did not, 3 if no guest could be started or prepared,
4 if the public repository has a suspension of the updates in force, 5 if the candidates changed nothing of ours
in the installed system (in both, nothing was learnt about the packages).
"""
import argparse, functools, hashlib, http.server, os, re, subprocess, sys, tarfile, threading, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
CAMADAS = ("painel", "pacman")  # by PackageKit, the service the Painel uses; by pacman


# ---------------------------------------------------------------- the verdict: facts in, checks out
def ler(d, nome):
    try:
        with open(f"{d}/{nome}", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def chaves(texto):
    return dict(l.split("=", 1) for l in (texto or "").splitlines() if "=" in l)


def repositorio(texto):
    """{package: version} from `pacman -Sl`."""
    return {f[1]: f[2] for f in (l.split() for l in (texto or "").splitlines()) if len(f) >= 3}


def fora_do_repositorio(ganchos, repo):
    """Hooks of packages that these packages do not include: told in the record, not judged."""
    return [h for pacote, h in ganchos if pacote not in repo]


def entrada_inicia(cfg, boot):
    """The menu has an entry of this system, and every kernel and boot image it names is in /boot."""
    blocos = re.findall(r"^menuentry [^\n]*'gnulinux-[^\n]*\n(.*?)^}", cfg or "", re.S | re.M)
    presentes = set((boot or "").split())
    for b in blocos:
        nucleo = re.findall(r"^\s*linux\s+(\S+)", b, re.M)
        imagens = [i for l in re.findall(r"^\s*initrd\s+(.+)$", b, re.M) for i in l.split()]
        if not nucleo or not imagens or not {os.path.basename(x) for x in nucleo + imagens} <= presentes:
            return False
    return bool(blocos)


def suspenso(d, agora):
    """The guest holds a checked state that suspends the updates, still within its date (both in UTC, ...Z)."""
    s = chaves(ler(d, "suspensao.txt"))
    return s.get("estado") == "suspenso" and s.get("vale-ate", "") > agora


def mudam(d):
    """{package: (installed, candidate)} of ours that the update had to change. The installed system comes from the
    published image, so this is what a person's machine goes through."""
    antes = dict(l.split()[:2] for l in (ler(d, "antes-pacotes.txt") or "").splitlines() if len(l.split()) >= 2)
    return {p: (antes[p], v) for p, v in repositorio(ler(d, "repo.txt")).items() if p in antes and antes[p] != v}


QUEM_DEVIA = "atualizado por quem devia"


def nada_mudou(d):
    """The guest told what it had and what the repository offers, and nothing of ours differed."""
    return bool((ler(d, "antes-pacotes.txt") or "").strip() and repositorio(ler(d, "repo.txt"))) and not mudam(d)


def resposta(falhas, suspensa, publico, provou):
    """The exit code. The candidates never answer "suspended": the guest cannot see the public state. The public
    repository never answers "proved nothing": there it is the Arch of the day that is being tried."""
    if publico and suspensa:
        return 4
    if not provou and not publico:
        return 5
    return 1 if falhas else 0


def julgar(d, como, ganchos, banco):
    """[(check, ok, detail)] for the facts in d. Every check is always there; a fact that is missing fails it.
    banco: the checksum of the candidates' database, None for the public repository."""
    antes, depois, visto, sem_rede = (chaves(ler(d, n)) for n in ("antes.txt", "depois.txt", "visto.txt", "sem-rede.txt"))
    repo = repositorio(ler(d, "repo.txt"))
    nossos = {l.split()[0]: l.split(None, 2)[1:] for l in (ler(d, "pacotes.txt") or "").splitlines() if len(l.split()) >= 3}
    registro, erros, nucleos = ler(d, "pacman.log") or "", ler(d, "erros.txt"), (ler(d, "nucleos.txt") or "").splitlines()
    instalados, lidos = ({os.path.basename(l) for l in (ler(d, n) or "").split()} for n in ("ganchos.txt", "lidos.txt"))
    lidos -= {os.path.basename(h) for h in re.findall(r"parsing hook file (\S+) failed", erros or "")}
    quem = "PACKAGEKIT" if como == "painel" else "ALPM"
    exigida = lambda c: {"PackageRequired", "DatabaseRequired"} <= set(c.get("sigs", "").split())
    linhas = "2" if banco else "0"
    atrasados = [f"{p} {' '.join(v)}" for p, v in nossos.items() if v[0] != repo.get(p) or "Signature" not in v[1]]
    faltam = [p for p, _ in ganchos if p in repo and p not in nossos]
    parados = [f"{p} {a} -> {b}" for p, (a, b) in mudam(d).items() if f"[{quem}] upgraded {p} ({a} -> {b})" not in registro]

    r = [
        ("assinatura exigida", exigida(antes) and exigida(depois) and antes["sigs"] == depois["sigs"], depois.get("sigs", "")),
        ("pacman.conf: só o endereço mudou" if banco else "pacman.conf intocado",
         antes.get("linhas") == depois.get("linhas") == linhas, ""),
        ("a atualização terminou", depois.get("saida") == "0", "saída " + depois.get("saida", "ausente")),
        (QUEM_DEVIA, re.search(rf"\[{quem}\] upgraded ", registro) is not None, quem),
        ("os nossos pacotes que mudam foram atualizados nesta transação",
         ler(d, "antes-pacotes.txt") is not None and not parados, "; ".join(parados)),
        ("nada ficou por atualizar", depois.get("pendentes") == "0", depois.get("pendentes", "")),
        ("versões instaladas, todas assinadas", bool(nossos) and not atrasados and not faltam, "; ".join(atrasados + faltam)),
        ("nenhuma biblioteca faltando nos nossos programas", depois.get("faltam") == "0", (ler(d, "bibliotecas.txt") or "").strip()[:300]),
        ("nenhum erro do pacman nem dos ganchos", erros == "", (erros or "").strip()[:300]),
        ("uma transação seguinte funciona", depois.get("segunda") == "0", "saída " + depois.get("segunda", "ausente")),
        ("/boot tem o kernel e a imagem de início", bool(nucleos) and all(l.endswith(" ok") for l in nucleos), "; ".join(nucleos)),
        ("menu de início: entrada do KoemaOS", entrada_inicia(ler(d, "grub.cfg"), ler(d, "boot.txt")), ""),
        ("menu de início na tela", visto.get("menu") == "1", ""),
        ("iniciou com o kernel novo", visto.get("nucleo") in [l.split()[0] for l in nucleos if l.strip()], visto.get("nucleo", "")),
        ("tela de login", visto.get("login") == "1" and visto.get("greetd") == "active" and visto.get("reinicios") == "0", ""),
        ("sessão", visto.get("sessao") == "1" and visto.get("painel") == "1", ""),
        ("nenhum serviço em falha", visto.get("falhas") == "0", visto.get("falhas", "")),
        ("nenhum programa caiu", visto.get("quedas") == "0", visto.get("quedas", "")),
    ]
    if banco:
        r += [("endereço público fora do alcance antes de haver rede",
               sem_rede == {"placas": "lo", "publico": "0.0.0.0", "guardado": "0"}, str(sem_rede)),
              ("nenhum estado de suspensão chegou ao convidado", bool(depois) and ler(d, "suspensao.txt") is None, ""),
              ("o banco é o destes pacotes", depois.get("banco") == banco, depois.get("banco", "")),
              ("os outros pacotes baixam com assinatura", depois.get("baixados") == "0", "saída " + depois.get("baixados", "ausente"))]
    if not repo:
        r.append(("a lista do repositório", False, "vazia"))
    fora = fora_do_repositorio(ganchos, repo) if repo else []
    for h in sorted(instalados | {h for _, h in ganchos if h not in fora}):
        r.append((f"gancho {h}", h in instalados and h in lidos, "" if h in instalados else "não está no sistema: o pacote deste repositório não o traz; remontado?"))
    return r


# ---------------------------------------------------------------- the guest
def modulo(nome):
    import importlib.util
    s = importlib.util.spec_from_file_location(nome.replace("-", "_"), f"{HERE}/{nome}.py")
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m


class SemConvidado(Exception):
    """The machine could not give a guest: nothing was learnt about the packages."""


def quantos_qemu():
    return subprocess.run(["pgrep", "-c", "qemu-system"], capture_output=True, text=True).stdout.strip()


def liga(ig, vm, espera=30, **opcoes):
    fim = time.time() + espera  # the guest before this one takes a moment to leave after its files are gone
    while (n := quantos_qemu()) != "0" and time.time() < fim:
        time.sleep(0.5)
    if n != "0":
        raise SemConvidado(f"{n} virtual machine(s) already running")
    try:
        vm.start(**opcoes)
    except ig.vd.VMError as e:
        raise SemConvidado(str(e))


def raiz(ig, vm):
    """A root shell on the serial port: the login prompt the installer driver left, then sudo."""
    ig.need("serial login prompt", ig.serial_wait(r"login:", 180))
    for _ in range(3):
        marca = len(ig.serial_text())
        time.sleep(2)
        ig.serial_send(ig.USER + "\r")
        if not ig.serial_wait(r"(senha|password):", 30, marca):
            continue
        time.sleep(2)
        ig.serial_send(ig.PASSWORD + "\r")
        time.sleep(6)
        ig.serial_send("exec bash --norc --noprofile\n")
        if vm.wait_for(cmd=f'test "$(id -un)" = {ig.USER}', timeout=30):
            break
    vm.sh(f'echo {ig.PASSWORD} | sudo -S -p "" true')
    ig.serial_send("exec sudo bash --norc --noprofile\n")
    time.sleep(3)
    ig.need("root shell on the serial port", vm.sh("id -u")[0].strip().endswith("0"))
    vm.sh("export LC_ALL=C PAGER=cat SYSTEMD_PAGER=cat; stty cols 200")


def menu_na_tela(ig, vm, segundos=15):
    """Pictures of the first seconds (the menu waits 5), then read: is the KoemaOS entry on the menu?
    Only the entries' near-white text is read: over the theme's picture the reader finds nothing."""
    fotos, fim = [], time.time() + segundos
    while time.time() < fim:
        foto = f"{ig.FOTOS}/inicio-{len(fotos):02d}.png"
        try:
            vm.shot(foto)
        except ig.vd.VMError:  # the menu's countdown chose the firmware, and the guest left
            break
        fotos.append(foto)
        time.sleep(0.5)
    return any([menu_tem_koemaos(ig, f) for f in fotos])


def menu_tem_koemaos(ig, foto):
    im = ig.Image.open(foto).convert("L")
    if im.size != (1280, 800):
        return False
    return ig.has(ig.ocr(im.crop((325, 285, 700, 640)).point(lambda p: 255 if p > 190 else 0), psm="6", scale=3), "KoemaOS: video seguro")


def entra(ig, vm):
    """Login on the login screen, by keys."""
    for _ in range(4):
        vm.click(640, 386)
        time.sleep(0.5)
        vm.key("ctrl+a", "backspace")
        time.sleep(0.4)
        for ch in ig.USER:
            vm.type(ch, abnt2=True)
            time.sleep(0.4)
        time.sleep(1)
        if ig.norm(ig.field_text(386, 440, 840).rstrip("| ")) == ig.norm(ig.USER):
            break
    vm.key("ret")
    ig.wait_text("password step of the login screen", "Senha", timeout=30, region=ig.GREETER)
    for ch in ig.PASSWORD:
        vm.type(ch, abnt2=True)
        time.sleep(0.4)
    vm.key("ret")


def camada(ig, como, volta, base, servidor):
    """One layer: update, restart, look. The facts go to <volta>/<como>/fatos; stops at the first thing that
    does not come (the verdict then misses the facts, and fails)."""
    d = f"{volta}/{como}"
    fatos = f"{d}/fatos"
    os.makedirs(fatos)
    os.makedirs(d + "/fotos")
    ig.DIR, ig.FOTOS, ig.LOG = d, d + "/fotos", d + "/log.txt"
    ig.NFOTO[0] = 0
    ig.vm = vm = ig.vd.VM(d)
    subprocess.run(["cp", "--no-preserve=mode", base + "/vars.fd", d + "/vars.fd"], check=True)
    visto = {}
    try:
        if servidor:
            ig.log(f"{como}: first start, a new layer over the installed disk, without a network card")
            liga(ig, vm, overlay=base + "/disk.qcow2", net=None)
            raiz(ig, vm)
            vm.put(HERE + "/ensaio-no-convidado.sh", "/root/e.sh")
            dito, rc = vm.sh(f"bash /root/e.sh prepara {servidor}")
            if rc:
                raise SemConvidado(f"the guest could not be prepared, and it was not given a network: {dito}")
            ig.serial_send("systemctl poweroff\n")
            ig.need("the guest powered off", ig.wait_gone(120))
        ig.log(f"{como}: start with the network")
        liga(ig, vm, net="real", **({} if servidor else {"overlay": base + "/disk.qcow2"}))
        raiz(ig, vm)
        ig.need("the network is up by itself", vm.wait_for(cmd="ip -4 -br addr | grep -q 10.0.2.15", timeout=60))
        vm.put(HERE + "/ensaio-no-convidado.sh", "/root/e.sh")
        vm.sh(f"(setsid bash /root/e.sh {como} {'candidatos' if servidor else ''} > /root/e.txt 2>&1 < /dev/null &); sleep 1")
        ig.need("the update came to an end", vm.wait_for(cmd="test -e /root/fim", timeout=2400))
        vm.get("/root/ensaio.tar.gz", d + "/fatos.tar.gz")
        with tarfile.open(d + "/fatos.tar.gz") as t:
            t.extractall(fatos, filter="data")
        ig.serial_send("systemctl reboot\n")
        ig.need("the guest restarted (QEMU left)", ig.wait_gone(180))
        ig.log("restarted; no key is pressed on the menu, and there is no network from here on")
        liga(ig, vm)
        visto["menu"] = int(menu_na_tela(ig, vm))
        ig.need("the guest went past the menu", vm.pid() is not None)
        raiz(ig, vm)
        ig.wait_text("login screen", "Entrar", "Usuario", timeout=120, shot="login", region=ig.GREETER)
        visto["login"] = 1
        entra(ig, vm)
        ig.need("session", vm.wait_for(cmd=f"pgrep -u {ig.USER} -f koema-shell > /dev/null && pgrep -u {ig.USER} -f koema-comp > /dev/null", timeout=120))
        visto["sessao"] = 1
        ig.wait_text("the desktop: the top panel", "Clima", timeout=90, shot="sessao", region=(490, 8, 790, 50))
        visto["painel"] = 1
        time.sleep(15)  # what falls right after the login falls by now
        vm.put(HERE + "/ensaio-no-convidado.sh", "/root/e.sh")
        visto.update(chaves(vm.sh("bash /root/e.sh visto")[0]))
    except (ig.Stop, ig.vd.VMError) as e:
        ig.log(f"STOPPED: {e}")
        if vm.pid():
            ig.foto("parou")
    finally:
        with open(fatos + "/visto.txt", "w") as f:
            f.writelines(f"{k}={v}\n" for k, v in visto.items())
        if vm.pid():
            vm.stop()


def servidor(pasta):
    """The candidates, only read, only on the loopback address."""
    class Mudo(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *a):
            pass
    return http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Mudo, directory=pasta))


def camadas(ig, volta, base, ganchos, banco, endereco, publico):
    """Both layers and their verdict, written to <volta>/veredito.txt; returns the exit code."""
    falhas, suspensa, provou = 0, False, True
    os.makedirs(volta, exist_ok=True)
    with open(volta + "/veredito.txt", "w") as f:
        for como in CAMADAS:
            t, d = time.time(), f"{volta}/{como}/fatos"
            try:
                camada(ig, como, volta, base, endereco)
            except SemConvidado as e:
                if not falhas:
                    raise
                f.write(f"== {como}: não rodou: {e}\n")  # the failure of the layer before it is the answer
                print(f"== {como}: não rodou: {e}", flush=True)
                break
            r = julgar(d, como, ganchos, banco)
            nada = nada_mudou(d)
            if nada:  # the one failure that this alone explains; any other is worth a look
                r = [x for x in r if x[1] or x[0] != QUEM_DEVIA]
            falhas += sum(not ok for _, ok, _ in r)
            linhas = [f"== {como}: {time.time() - t:.0f} s"]
            linhas += [f"{'ok    ' if ok else 'FALHOU'} {nome}" + (f" [{det}]" if det else "") for nome, ok, det in r]
            repo = repositorio(ler(d, "repo.txt"))
            linhas += [f"nota   gancho {h}: o pacote dele não está neste repositório" for h in fora_do_repositorio(ganchos, repo)]
            linhas += [f"nota   {l}" for l in (ler(d, "ssh.txt") or "").splitlines()]
            nossos = mudam(d)
            provou = provou and not nada
            linhas.append("nota   pacotes nossos que mudaram: " + (", ".join(f"{p} {a} -> {b}" for p, (a, b) in nossos.items()) or "nenhum"))
            if "] upgraded linux (" not in (ler(d, "pacman.log") or ""):
                linhas.append("nota   o kernel não mudou: um defeito que só aparece com kernel novo não foi exercitado")
            if suspenso(d, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())):
                suspensa = True
                linhas.append("nota   há uma suspensão das atualizações em vigor no convidado")
            if endereco:
                linhas.append("nota   repo.koemaos.com.br fora do alcance do convidado (/etc/hosts): uma suspensão em vigor não foi consultada")
            f.write("\n".join(linhas) + "\n")
            print("\n".join(linhas), flush=True)
    rc = resposta(falhas, suspensa, publico, provou)
    for como in CAMADAS:  # the facts and the pictures stay; the disks only when there is something to look into
        disco = f"{volta}/{como}/disk.qcow2"
        if falhas and os.path.exists(disco):
            print(f"nota   o disco ficou para exame, apague depois: {disco}", flush=True)
        elif os.path.exists(disco):
            os.unlink(disco)
    return rc


def parar_limpo():
    modulo("vm-instalar").parar_limpo()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for o in ("--pasta", "--volta", "--iso", "--soma-iso", "--ganchos"):
        ap.add_argument(o, required=True)
    onde = ap.add_mutually_exclusive_group(required=True)
    onde.add_argument("--repo")
    onde.add_argument("--publico", action="store_true")
    a = ap.parse_args()
    ganchos = [tuple(l.split(None, 1)) for l in a.ganchos.splitlines()]
    pasta, volta = os.path.abspath(a.pasta), os.path.abspath(a.volta)
    ig = modulo("vm-instalar")

    # the installed system: made once for each image, then only read
    base = f"{pasta}/base-{os.path.basename(a.iso).removesuffix('.iso')}"
    if not os.path.exists(base + "/pronta"):
        print("installing the image (once for each image)...", flush=True)
        filho = subprocess.Popen([sys.executable, HERE + "/vm-instalar.py", a.iso, base])
        try:
            rc = filho.wait()
        finally:
            if filho.poll() is None:
                filho.terminate()  # it powers its own guest off
                filho.wait()
        if rc:
            raise SemConvidado("the image did not install: see " + base)
        for f in ("disk.qcow2", "vars.fd"):
            os.chmod(f"{base}/{f}", 0o444)
        with open(base + "/pronta", "w") as f:
            f.write(a.soma_iso + "\n")

    banco = endereco = None
    if a.repo:
        with open(a.repo + "/x86_64/koemaos.db", "rb") as f:
            banco = hashlib.sha256(f.read()).hexdigest()
        s = servidor(a.repo)
        threading.Thread(target=s.serve_forever, daemon=True).start()
        endereco = f"http://10.0.2.2:{s.server_port}"  # what the guest calls this machine
    return camadas(ig, volta, base, ganchos, banco, endereco, a.publico)


if __name__ == "__main__":
    parar_limpo()
    try:
        sys.exit(main())
    except SemConvidado as e:
        print(f"ensaio-convidado: {e}", file=sys.stderr)
        sys.exit(3)
    except Exception:
        traceback.print_exc()
        sys.exit(1)
