# Test of the library's own phrases in Spanish, and of the pause of a text longer than the screen in
# both languages (GPL-3.0-or-later). The language is read at each phrase: it may change in here.
import os
import unittest
from unittest import mock

os.environ["LC_ALL"] = "C"

from simpleline.render.adv_widgets import ErrorDialog, YesNoDialog
from simpleline.render.prompt import Prompt
from simpleline.render.screen import InputState
from simpleline.utils.i18n import _


class Phrases(unittest.TestCase):
    def in_language(self, language):
        return mock.patch.dict(os.environ, LANGUAGE=language)

    def test_the_phrases_in_spanish(self):
        with self.in_language("es"):
            self.assertEqual(YesNoDialog("¿Borrar?").prompt().message, "Responde «sí» o «no»")
            self.assertEqual(ErrorDialog("x").prompt().message, "Pulsa ENTER para salir")
            self.assertEqual(_("Enter your passphrase"), "Introduce tu contraseña")
            prompt = Prompt()
            prompt.add_continue_option()
            self.assertEqual(str(prompt), "Elige una de las opciones anteriores ['c' para continuar]: ")

    def test_si_with_or_without_the_accent_says_yes(self):
        with self.in_language("es"):
            for key in ("sí", "Sí", "si", "yes"):
                dialog = YesNoDialog("¿Borrar?")
                self.assertEqual(dialog.input(None, key), InputState.PROCESSED_AND_CLOSE, key)
                self.assertTrue(dialog.answer, key)

    def test_in_spanish_nothing_else_says_yes(self):
        with self.in_language("es"):
            for key in ("", "sim", "s", "quizás"):
                dialog = YesNoDialog("¿Borrar?")
                self.assertEqual(dialog.input(None, key), InputState.DISCARDED, key)
                self.assertIsNone(dialog.answer, key)

    def test_si_is_a_yes_in_spanish_only(self):
        for language in ("pt_BR", "en"):
            with self.in_language(language):
                self.assertEqual(YesNoDialog("?").input(None, "si"), InputState.DISCARDED, language)

    def test_the_pause_in_each_language(self):
        for language, said in (
            ("pt_BR", "\nPressione ENTER para continuar"),
            ("es", "\nPulsa ENTER para continuar"),
            ("en", "\nPress ENTER to continue"),
        ):
            with self.in_language(language):
                self.assertEqual(_("\nPress %s to continue") % Prompt.ENTER, said)


if __name__ == "__main__":
    unittest.main()
