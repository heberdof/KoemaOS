#!/usr/bin/env python3
"""Tries the verdict of scripts/ensaio-convidado.py, without a virtual machine: facts as a good guest leaves
them must pass every check, and each fact spoilt or missing must fail the check that is about it.
Usage: scripts/testes/ensaio-convidado.py"""
import importlib.util, os, signal, subprocess, sys, tempfile, time, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("ec", os.path.join(HERE, "..", "ensaio-convidado.py"))
ec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ec)

BANCO = "a" * 64
NOSSOS = "os nossos pacotes que mudam foram atualizados nesta transação"
GANCHOS = [("koema-hw", "95-koema-hw.hook"), ("koema-hw", "koema-hw-menu.hook"), ("ainda-nao-montado", "00-novo.hook")]
SIG = "PackageRequired PackageTrustedOnly DatabaseRequired DatabaseTrustedOnly"
ENTRADA = """menuentry 'KoemaOS' --class os $menuentry_id_option 'gnulinux-linux-advanced-abc' {
\tload_video
\tlinux\t/vmlinuz-linux root=UUID=abc rw quiet splash
\tinitrd\t/amd-ucode.img /initramfs-linux.img
}
"""
FIRMWARE = "menuentry 'Configurações do firmware' $menuentry_id_option 'uefi-firmware' {\n\tfwsetup\n}\n"
BONS = {
    "sem-rede.txt": "placas=lo\npublico=0.0.0.0\nguardado=0\n",
    "antes.txt": f"sigs={SIG}\nlinhas=2\n",
    "depois.txt": f"sigs={SIG}\nlinhas=2\nsaida=0\nsegunda=0\nbaixados=0\nbanco={BANCO}\npendentes=0\nfaltam=0\n",
    "antes-pacotes.txt": "bash 5.3-1\nkoema-comp r1-1\nkoema-hw r1-1\nlinux 7.3.9.arch1-1\n",
    "repo.txt": "koemaos koema-comp r2-1 [installed]\nkoemaos koema-hw r2-1 [installed]\nkoemaos so-na-imagem 5-1\n",
    "pacotes.txt": "koema-comp r2-1 SHA-256 Sum  Signature\nkoema-hw r2-1 SHA-256 Sum  Signature\n",
    "pacman.log": "[x] [PACMAN] starting full system upgrade\n[x] [ALPM] upgraded koema-comp (r1-1 -> r2-1)\n"
                  "[x] [ALPM] upgraded koema-hw (r1-1 -> r2-1)\n[x] [ALPM] upgraded linux (7.3.9.arch1-1 -> 7.3.10.arch1-1)\n",
    "ganchos.txt": "/usr/share/libalpm/hooks/95-koema-hw.hook\n/usr/share/libalpm/hooks/koema-hw-menu.hook\n",
    "lidos.txt": "/usr/share/libalpm/hooks/90-mkinitcpio-install.hook\n/usr/share/libalpm/hooks/95-koema-hw.hook\n"
                 "/usr/share/libalpm/hooks/koema-hw-menu.hook\n",
    "erros.txt": "",
    "nucleos.txt": "7.3.10-arch1-1 linux ok\n",
    "boot.txt": "amd-ucode.img\ngrub\ninitramfs-linux.img\nvmlinuz-linux\n",
    "grub.cfg": ENTRADA + FIRMWARE,
    "visto.txt": "menu=1\nlogin=1\nsessao=1\npainel=1\nnucleo=7.3.10-arch1-1\ngreetd=active\nreinicios=0\nfalhas=0\nquedas=0\n",
}


class Veredito(unittest.TestCase):
    def falhas(self, como="pacman", publico=False, **mudado):
        """The names of the failed checks with those files changed (None: the file is not there)."""
        if publico:
            mudado = {"sem-rede__txt": None, **mudado}  # nothing is prepared for the public repository
        with tempfile.TemporaryDirectory() as d:
            for nome, texto in {**BONS, **{k.replace("__", "."): v for k, v in mudado.items()}}.items():
                if texto is not None:
                    with open(f"{d}/{nome}", "w") as f:
                        f.write(texto)
            r = ec.julgar(d, como, GANCHOS, None if publico else BANCO)
        self.assertGreater(len(r), 10)
        return [nome for nome, ok, _ in r if not ok]

    def troca(self, arquivo, a, b):
        self.assertIn(a, BONS[arquivo])
        return {arquivo.replace(".", "__"): BONS[arquivo].replace(a, b)}

    def test_a_good_guest_passes_everything(self):
        self.assertEqual(self.falhas(), [])

    def test_by_the_service_the_log_says_packagekit(self):
        self.assertEqual(self.falhas("painel"), ["atualizado por quem devia", NOSSOS])
        self.assertEqual(self.falhas("painel", **self.troca("pacman.log", "[ALPM] upgraded", "[PACKAGEKIT] upgraded")), [])

    def test_the_public_repository_has_the_configuration_untouched(self):
        t = {k: v for a in ("antes.txt", "depois.txt") for k, v in self.troca(a, "linhas=2", "linhas=0").items()}
        self.assertEqual(self.falhas(publico=True, **t), [])
        self.assertIn("pacman.conf", self.falhas(publico=True)[0])

    def test_each_missing_file_fails(self):
        for nome in BONS:
            with self.subTest(nome):
                self.assertNotEqual(self.falhas(**{nome.replace(".", "__"): None}), [])

    def test_no_facts_at_all_fails_every_check(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual([n for n, ok, _ in ec.julgar(d, "pacman", GANCHOS, BANCO) if ok], [])

    def test_each_spoilt_fact_fails_its_check(self):
        casos = [
            ("depois.txt", "pendentes=0\n", "", "nada ficou por atualizar"),
            ("visto.txt", "falhas=0\n", "", "nenhum serviço em falha"),
            ("visto.txt", "quedas=0\n", "", "nenhum programa caiu"),
            ("sem-rede.txt", "placas=lo", "placas=ens3 lo", "endereço público fora do alcance antes de haver rede"),
            ("sem-rede.txt", "publico=0.0.0.0", "publico=", "endereço público fora do alcance antes de haver rede"),
            ("sem-rede.txt", "guardado=0", "guardado=1", "endereço público fora do alcance antes de haver rede"),
            ("antes.txt", "DatabaseRequired", "DatabaseOptional", "assinatura exigida"),
            ("depois.txt", "PackageRequired", "PackageNever", "assinatura exigida"),
            ("depois.txt", "linhas=2", "linhas=4", "pacman.conf: só o endereço mudou"),
            ("depois.txt", "saida=0", "saida=1", "a atualização terminou"),
            ("depois.txt", "saida=0\n", "", "a atualização terminou"),
            ("depois.txt", "pendentes=0", "pendentes=3", "nada ficou por atualizar"),
            ("depois.txt", BANCO, "b" * 64, "o banco é o destes pacotes"),
            ("depois.txt", "baixados=0", "baixados=1", "os outros pacotes baixam com assinatura"),
            ("depois.txt", "faltam=0", "faltam=1", "nenhuma biblioteca faltando nos nossos programas"),
            ("depois.txt", "segunda=0", "segunda=1", "uma transação seguinte funciona"),
            ("pacotes.txt", "koema-hw r2-1", "koema-hw r1-1", "versões instaladas, todas assinadas"),
            ("pacotes.txt", "koema-hw r2-1 SHA-256 Sum  Signature", "koema-hw r2-1 SHA-256 Sum", "versões instaladas, todas assinadas"),
            ("pacotes.txt", "koema-hw r2-1 SHA-256 Sum  Signature\n", "", "versões instaladas, todas assinadas"),
            ("pacman.log", "upgraded", "reinstalled", "atualizado por quem devia"),
            ("pacman.log", "upgraded koema-hw (r1-1 -> r2-1)", "installed koema-hw (r2-1)", NOSSOS),
            ("pacman.log", "upgraded koema-comp (r1-1 -> r2-1)", "upgraded koema-comp (r1-1 -> r3-1)", NOSSOS),
            ("ganchos.txt", "/usr/share/libalpm/hooks/koema-hw-menu.hook\n", "", "gancho koema-hw-menu.hook"),
            ("lidos.txt", "/usr/share/libalpm/hooks/95-koema-hw.hook\n", "", "gancho 95-koema-hw.hook"),
            ("repo.txt", "koema-hw r2-1 [installed]", "outro 1-1", "versões instaladas, todas assinadas"),
            ("nucleos.txt", " ok", " falta", "/boot tem o kernel e a imagem de início"),
            ("visto.txt", "menu=1", "menu=0", "menu de início na tela"),
            ("visto.txt", "login=1", "login=0", "tela de login"),
            ("visto.txt", "greetd=active", "greetd=failed", "tela de login"),
            ("visto.txt", "reinicios=0", "reinicios=5", "tela de login"),
            ("visto.txt", "nucleo=7.3.10-arch1-1", "nucleo=7.3.9-arch1-1", "iniciou com o kernel novo"),
            ("visto.txt", "sessao=1", "sessao=0", "sessão"),
            ("visto.txt", "painel=1", "painel=0", "sessão"),
            ("visto.txt", "falhas=0", "falhas=1", "nenhum serviço em falha"),
            ("visto.txt", "quedas=0", "quedas=1", "nenhum programa caiu"),
        ]
        for arquivo, a, b, check in casos:
            with self.subTest(f"{arquivo}: {a!r} -> {b!r}"):
                self.assertIn(check, self.falhas(**self.troca(arquivo, a, b)))

    def test_a_state_of_the_suspension_seen_by_the_candidates_guest_fails(self):
        self.assertEqual(self.falhas(suspensao__txt="estado=liberado\n"), ["nenhum estado de suspensão chegou ao convidado"])
        t = {k: v for a in ("antes.txt", "depois.txt") for k, v in self.troca(a, "linhas=2", "linhas=0").items()}
        self.assertEqual(self.falhas(publico=True, suspensao__txt="estado=liberado\n", **t), [])

    def test_a_line_of_error_of_pacman_fails(self):
        for linha in ("error: command failed to execute correctly", "error: hook /usr/share/libalpm/hooks/x.hook line 3: invalid option NetworkAccess"):
            self.assertEqual(self.falhas(erros__txt=linha + "\n"), ["nenhum erro do pacman nem dos ganchos"])

    def test_a_hook_that_pacman_refuses_fails_by_its_name(self):
        linha = "debug: parsing hook file /usr/share/libalpm/hooks/95-koema-hw.hook failed\n"
        self.assertEqual(self.falhas(erros__txt=linha), ["nenhum erro do pacman nem dos ganchos", "gancho 95-koema-hw.hook"])

    def test_a_suspension_is_in_force_only_until_its_date(self):
        def suspenso(texto):
            with tempfile.TemporaryDirectory() as d:
                if texto is not None:
                    with open(f"{d}/suspensao.txt", "w") as f:
                        f.write(texto)
                return ec.suspenso(d, "2026-12-26T00:00:00Z")
        s = "formato=1\nestado=suspenso\nassinado=2026-12-24T20:30:00Z\nvale-ate=2026-12-31T20:30:00Z\nmotivo.en=x=y\n"
        self.assertTrue(suspenso(s))
        self.assertFalse(suspenso(s.replace("2026-12-31", "2026-12-25")))
        self.assertFalse(suspenso(s.replace("suspenso", "liberado")))
        self.assertFalse(suspenso(s.replace("vale-ate", "outra")))
        self.assertFalse(suspenso(""))
        self.assertFalse(suspenso(None))

    def test_a_guest_starts_only_when_no_other_runs(self):
        class Vm:
            ligada = False
            def start(self, **o):
                self.ligada = True
        def liga(*contagens):  # what pgrep says each time it is asked; the last answer stays
            resta = list(contagens)
            ec.quantos_qemu = lambda: resta.pop(0) if len(resta) > 1 else resta[0]
            vm = Vm()
            ec.liga(type("ig", (), {"vd": type("vd", (), {"VMError": RuntimeError})}), vm, espera=0.05)
            return vm.ligada
        guardado = ec.quantos_qemu
        try:
            self.assertTrue(liga("0"))
            self.assertTrue(liga("1", "0"))  # the guest before this one, still leaving
            self.assertRaises(ec.SemConvidado, liga, "1")
        finally:
            ec.quantos_qemu = guardado

    def test_a_guest_that_leaves_at_the_menu_still_has_its_pictures_read(self):
        class Vm:
            fotos = 0
            def shot(self, f):
                self.fotos += 1
                if self.fotos == 3:
                    raise RuntimeError("no QMP socket")
        lidas = []
        guardado, ec.menu_tem_koemaos = ec.menu_tem_koemaos, lambda ig, f: lidas.append(f) or False
        try:
            ig = type("ig", (), {"FOTOS": "f", "vd": type("vd", (), {"VMError": RuntimeError})})
            self.assertFalse(ec.menu_na_tela(ig, Vm()))
        finally:
            ec.menu_tem_koemaos = guardado
        self.assertEqual(len(lidas), 2)

    def test_the_answer(self):
        r = lambda falhas=0, suspensa=False, publico=False, provou=True: ec.resposta(falhas, suspensa, publico, provou)
        self.assertEqual(r(), 0)
        self.assertEqual(r(falhas=2, publico=True), 1)
        self.assertEqual(r(falhas=2, suspensa=True, publico=True), 4)
        self.assertEqual(r(suspensa=True, publico=True), 4)
        self.assertEqual(r(falhas=2, suspensa=True), 1)
        self.assertEqual(r(provou=False), 5)
        # nothing upgraded also means no hook ran and nobody updated: those failures say nothing of the packages
        self.assertEqual(r(falhas=9, provou=False), 5)
        self.assertEqual(r(publico=True, provou=False), 0)  # there it is the Arch of the day that is tried

    def test_what_of_ours_the_update_changes(self):
        with tempfile.TemporaryDirectory() as d:
            for n in ("repo.txt", "antes-pacotes.txt"):
                with open(f"{d}/{n}", "w") as f:
                    f.write(BONS[n])
            self.assertEqual(ec.mudam(d), {"koema-comp": ("r1-1", "r2-1"), "koema-hw": ("r1-1", "r2-1")})
            with open(f"{d}/antes-pacotes.txt", "w") as f:  # an image that already had the candidates
                f.write("bash 5.3-1\nkoema-comp r2-1\nkoema-hw r2-1\n")
            self.assertEqual(ec.mudam(d), {})
            self.assertTrue(ec.nada_mudou(d))
            for n in ("repo.txt", "antes-pacotes.txt"):  # a guest that never told is a failure, not a round without news
                os.rename(f"{d}/{n}", f"{d}/fora")
                self.assertFalse(ec.nada_mudou(d), n)
                open(f"{d}/{n}", "w").close()
                self.assertFalse(ec.nada_mudou(d), n + " empty")
                os.rename(f"{d}/fora", f"{d}/{n}")

    def test_the_first_layer_failed_and_the_second_could_not_start(self):
        feitas = []
        def camada(ig, como, volta, *a):
            if feitas:
                raise ec.SemConvidado("another one")
            feitas.append(como)
            os.makedirs(f"{volta}/{como}/fatos")
        with tempfile.TemporaryDirectory() as d:
            guardado, ec.camada = ec.camada, camada
            try:
                self.assertEqual(ec.camadas(None, d, None, GANCHOS, BANCO, None, False), 1)
                self.assertRaises(ec.SemConvidado, ec.camadas, None, d + "/x", None, GANCHOS, BANCO, None, False)
            finally:
                ec.camada = guardado
            with open(d + "/veredito.txt") as f:
                self.assertIn("another one", f.read())

    def test_nothing_changed_the_real_failures_are_told_from_the_expected_one(self):
        def volta(d, **fatos):
            def camada(ig, como, volta, *a):
                f = f"{volta}/{como}/fatos"
                os.makedirs(f)
                open(f"{volta}/{como}/disk.qcow2", "w").close()
                todos = {**BONS, "antes-pacotes.txt": "koema-comp r2-1\nkoema-hw r2-1\n", "pacman.log": "", **fatos}
                for n, t in todos.items():
                    with open(f"{f}/{n}", "w") as g:
                        g.write(t)
            guardado, ec.camada = ec.camada, camada
            try:
                rc = ec.camadas(None, d, None, GANCHOS, BANCO, "x", False)
            finally:
                ec.camada = guardado
            with open(d + "/veredito.txt") as f:
                return rc, [l for l in f.read().splitlines() if l.startswith("FALHOU")], os.path.exists(d + "/pacman/disk.qcow2")
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(volta(d + "/limpa"), (5, [], False))
            rc, falhas, disco = volta(d + "/quebrada", **{"visto.txt": BONS["visto.txt"].replace("menu=1", "menu=0")})
            self.assertEqual((rc, falhas, disco), (5, ["FALHOU menu de início na tela"] * 2, True))

    def test_told_to_stop_it_still_cleans_up(self):
        for s in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            for nome in ("ensaio-convidado.py", "vm-instalar.py"):
                p = subprocess.Popen([sys.executable, "-B", "-c", f"""
import importlib.util, time
s = importlib.util.spec_from_file_location("m", {os.path.join(HERE, "..", nome)!r})
m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
m.parar_limpo()
try:
    print("pronto", flush=True); time.sleep(20)
finally:
    print("limpo", flush=True)"""], stdout=subprocess.PIPE, text=True)
                with self.subTest(f"{nome} {s.name}"):
                    self.assertEqual(p.stdout.readline(), "pronto\n")
                    p.send_signal(s)
                    self.assertEqual(p.communicate(timeout=15)[0], "limpo\n")
                    self.assertNotEqual(p.returncode, 0)

    def test_the_candidates_are_served_only_on_the_loopback_address(self):
        with tempfile.TemporaryDirectory() as d:
            s = ec.servidor(d)
            try:
                self.assertEqual(s.server_address[0], "127.0.0.1")
            finally:
                s.server_close()

    def test_the_menu_that_lost_the_system_fails(self):
        menu = "menu de início: entrada do KoemaOS"
        self.assertEqual(self.falhas(grub__cfg=FIRMWARE), [menu])
        self.assertEqual(self.falhas(grub__cfg=ENTRADA.replace("\tinitrd\t/amd-ucode.img /initramfs-linux.img\n", "") + FIRMWARE), [menu])
        self.assertEqual(self.falhas(grub__cfg=ENTRADA.replace("vmlinuz-linux ", "vmlinuz-velho ") + FIRMWARE), [menu])
        self.assertEqual(self.falhas(boot__txt="grub\nvmlinuz-linux\n"), [menu])

    def test_a_hook_of_a_package_that_is_not_in_the_repository_is_told_and_not_failed(self):
        self.assertEqual([h for h in ec.fora_do_repositorio(GANCHOS, {"koema-hw": "r2-1"})], ["00-novo.hook"])


if __name__ == "__main__":
    unittest.main()
