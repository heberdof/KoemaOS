# Test (GPL-3.0-or-later): a live session that was updated lost the modules of its running kernel. The
# installer says so in the language of the session and ends, before anything is asked or started.
# The real folder is never touched: the version of the running kernel is what is made up.
import os
import subprocess
import sys
import tempfile
import unittest

from pyanaconda import startup_utils

SENTENCES = {
    "pt_BR": "Esta sessão ao vivo foi atualizada depois de ligar, e o instalador não consegue mais preparar o "
             "disco. Nada foi alterado. Reinicie o computador pela imagem de instalação e abra o instalador de novo.",
    "en": "This live session was updated after it started, and the installer can no longer prepare the disk. "
          "Nothing was changed. Restart the computer from the installation image and open the installer again.",
    "es": "Esta sesión en vivo se actualizó después de iniciar, y el instalador ya no puede preparar el disco. "
          "No se cambió nada. Reinicia el equipo desde la imagen de instalación y abre el instalador de nuevo.",
}

# the installer itself, on a live session whose kernel has no folder. --dirinstall with --liveinst is refused
# right after the check, so without the check this ends there too, with another status and another text
RUN = """
import os, runpy, sys
real, isdir = os.uname(), os.path.isdir
os.uname = lambda: os.uname_result((real.sysname, real.nodename, "0.0.0-updated", real.version, real.machine))
os.path.isdir = lambda path: path == "/run/archiso" or isdir(path)
sys.argv = ["anaconda", sys.argv[1], "--liveinst", "--dirinstall", "/nowhere"]
runpy.run_path("/usr/bin/anaconda", run_name="__main__")
"""


class UpdatedLiveSession(unittest.TestCase):
    def test_only_a_live_session_without_the_modules_was_updated(self):
        with tempfile.TemporaryDirectory() as root:
            live, modules = os.path.join(root, "archiso"), os.path.join(root, "modules")
            os.makedirs(os.path.join(modules, "0.0.1-newer"))
            self.assertFalse(startup_utils.live_session_was_updated(live, modules))  # not a live session
            os.mkdir(live)
            self.assertTrue(startup_utils.live_session_was_updated(live, modules))
            folder = os.path.join(modules, os.uname().release)
            os.makedirs(os.path.join(folder, "extramodules"))
            # pacman leaves the folder when a module of another package is still in it
            self.assertTrue(startup_utils.live_session_was_updated(live, modules))
            open(os.path.join(folder, "modules.order"), "w").close()
            self.assertFalse(startup_utils.live_session_was_updated(live, modules))

    @unittest.skipUnless(os.geteuid() == 0, "the installer only starts as root")
    def test_both_installers_say_it_in_the_language_of_the_session_and_end(self):
        for language, sentence in SENTENCES.items():
            for mode in ("--graphical", "--text"):
                with self.subTest(language=language, mode=mode):
                    done = subprocess.run([sys.executable, "-c", RUN, mode], capture_output=True, text=True, timeout=120,
                                          env={**os.environ, "LANGUAGE": language, "PYTHONIOENCODING": "utf-8"})
                    self.assertIn(sentence, " ".join(done.stdout.split()), done.stderr)  # the lines are wrapped
                    self.assertEqual(done.returncode, 5)
                    self.assertNotIn("--dirinstall", done.stdout)


if __name__ == "__main__":
    unittest.main()
