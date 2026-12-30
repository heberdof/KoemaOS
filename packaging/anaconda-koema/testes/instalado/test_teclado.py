# Tests of the live session's keyboard layouts (GPL-3.0-or-later). The first class needs only the file under
# test: testes/teclado-ao-vivo.sh runs it from the source with the patches on.
import os
import tempfile
import tomllib
import unittest
from unittest import mock

from pyanaconda.modules.localization import live_compositor

IMAGE = "[idle]\nlock_after = 0\nsuspend_on_battery_after = 0\n"


class LayoutsInTheFile(unittest.TestCase):
    def test_the_layout_and_the_variant_go_in_and_the_rest_stays(self):
        new = live_compositor.with_layouts(IMAGE, [("br", ""), ("us", "intl")])
        self.assertTrue(new.startswith(IMAGE))
        self.assertEqual(tomllib.loads(new), {
            "idle": {"lock_after": 0, "suspend_on_battery_after": 0},
            "keyboard": {"layouts": [{"layout": "br"}, {"layout": "us", "variant": "intl"}]}})

    def test_another_layout_takes_the_place_of_the_one_before(self):
        files = (
            live_compositor.with_layouts(IMAGE, [("br", "")]),
            '# mine\n[keyboard]\nnumlock = false\nlayouts = [\n  { layout = "br" }, # home\n  { layout = "us" },\n]\n'
            'repeat_rate = 30\n\n[[rules]]\napp_id = "x"\n',
            '[keyboard]\nlayouts = []',
        )
        for text in files:
            with self.subTest(text=text):
                wanted = tomllib.loads(text)
                wanted["keyboard"]["layouts"] = [{"layout": "latam"}]
                new = live_compositor.with_layouts(text, [("latam", "")])
                self.assertEqual(tomllib.loads(new), wanted)
                self.assertEqual("# mine" in new, "# mine" in text)

    def test_a_file_it_does_not_follow_stays_as_it_is(self):
        for text in ('keyboard = { layouts = [{ layout = "us" }] }\n', "[keyboard\n"):
            with self.subTest(text=text), tempfile.NamedTemporaryFile("w+") as fobj:
                fobj.write(text)
                fobj.flush()
                with self.assertLogs("anaconda.modules.localization.live_compositor", "WARNING"):
                    live_compositor.set_live_layouts(["br"], fobj.name)
                with open(fobj.name) as again:
                    self.assertEqual(again.read(), text)

    def test_what_anaconda_calls_a_layout_is_read(self):
        with tempfile.NamedTemporaryFile("w+") as fobj:
            fobj.write(IMAGE)
            fobj.flush()
            live_compositor.set_live_layouts(["us", "br (nodeadkeys)", "", "bad layout"], fobj.name)
            with open(fobj.name) as again:
                self.assertEqual(tomllib.loads(again.read())["keyboard"]["layouts"],
                                 [{"layout": "us"}, {"layout": "br", "variant": "nodeadkeys"}])

    def test_without_the_live_user_nothing_is_raised(self):
        with mock.patch.object(live_compositor.pwd, "getpwnam", side_effect=KeyError("liveuser")), \
                self.assertLogs("anaconda.modules.localization.live_compositor", "WARNING"):
            live_compositor.set_live_layouts(["br"])


class TheInstaller(unittest.TestCase):
    """The real service, with localed and the file replaced."""

    def setUp(self):
        from pyanaconda.modules.localization import localed, localization
        self.path = os.path.join(tempfile.mkdtemp(), "koema-comp.toml")
        with open(self.path, "w") as fobj:
            fobj.write(IMAGE)
        real = live_compositor.set_live_layouts
        system = type(localed.conf.system)
        self.live = mock.PropertyMock(return_value=True)
        self.booted = mock.PropertyMock(return_value=True)
        proxy = self.localed = mock.Mock(X11Layout="", X11Variant="", X11Options="")
        for patched in (
            mock.patch.object(localed, "SystemBus"),
            mock.patch.object(localed, "LOCALED", **{"get_proxy.return_value": proxy}),
            mock.patch.object(localed, "set_live_layouts", lambda specs: real(specs, self.path), create=True),
            mock.patch.object(system, "_is_live_os", self.live),
            mock.patch.object(system, "_is_booted_os", self.booted),
        ):
            patched.start()
            self.addCleanup(patched.stop)
        self.service = localization.LocalizationService()

    def layouts(self):
        with open(self.path) as fobj:
            return [each["layout"] + (" (%s)" % each["variant"] if "variant" in each else "")
                    for each in tomllib.loads(fobj.read()).get("keyboard", {}).get("layouts", [])]

    def test_the_live_session_follows_the_language(self):
        for language, layout in (("pt_BR.UTF-8", "br"), ("es_MX.UTF-8", "latam"), ("es_ES.UTF-8", "es"),
                                 ("en_US.UTF-8", "us")):
            with self.subTest(language=language):
                self.service.set_language(language)
                self.service.set_x_layouts([])
                self.service.set_x_keyboard_defaults()
                self.assertEqual(self.layouts(), [layout])
                self.assertEqual(self.service.x_layouts, [layout])  # what the installed system gets

    def test_the_live_session_follows_the_keyboard_picked_by_hand(self):
        self.service.set_compositor_layouts(["us (intl)", "br"], [])
        self.assertEqual(self.layouts(), ["us (intl)", "br"])

    def test_outside_a_live_session_nothing_is_written(self):
        self.live.return_value = False
        self.service.set_compositor_layouts(["br"], [])
        self.assertEqual(self.layouts(), [])

    def text_language_screen(self):
        """The language screen of the text interface, talking to the real service without D-Bus."""
        from pyanaconda.ui.tui.spokes import language_support
        service = self.service

        class Proxy:
            Language = property(lambda _: service.language, lambda _, value: service.set_language(value))
            XLayouts = property(lambda _: service.x_layouts, lambda _, value: service.set_x_layouts(value))
            VirtualConsoleKeymap = property(lambda _: service.vc_keymap)
            KeyboardKickstarted = property(lambda _: service.keyboard_seen)
            LayoutSwitchOptions = property(lambda _: service.switch_options)
            SetXKeyboardDefaults = staticmethod(service.set_x_keyboard_defaults)
            SetCompositorLayouts = staticmethod(service.set_compositor_layouts)

        for patched in (
            mock.patch.object(language_support, "LOCALIZATION", **{"get_proxy.return_value": Proxy()}),
            mock.patch.object(language_support, "is_module_available", lambda module: False),
        ):
            patched.start()
            self.addCleanup(patched.stop)
        return language_support.LangSpoke(None, None, None)

    def test_the_text_installer_has_the_keyboard_before_any_password(self):
        self.service.set_language("pt_BR.UTF-8")
        self.text_language_screen()
        self.assertEqual(self.layouts(), ["br"])

    def test_the_text_installer_changes_the_keyboard_with_the_language(self):
        self.service.set_language("pt_BR.UTF-8")
        screen = self.text_language_screen()
        screen._selected = "es_MX.UTF-8"
        screen.apply()
        self.assertEqual(self.layouts(), ["latam"])
        self.assertEqual(self.service.x_layouts, ["latam"])

    def test_the_text_installer_keeps_the_keyboard_of_the_kernel_line(self):
        self.service.set_language("pt_BR.UTF-8")
        self.service.set_x_layouts(["us"])
        self.service.set_keyboard_seen(True)
        screen = self.text_language_screen()
        screen._selected = "es_MX.UTF-8"
        screen.apply()
        self.assertEqual(self.service.x_layouts, ["us"])
        self.assertEqual(self.layouts(), ["us"])  # the live session too

    def console_keymaps_from_layouts(self):
        """The layouts that localed was asked to load in the console too (its fifth argument)."""
        return [call.args[0] for call in self.localed.SetX11Keyboard.call_args_list if call.args[4]]

    def test_the_text_installer_in_a_console_loads_the_keymap_of_the_language(self):
        self.service.set_language("pt_BR.UTF-8")
        screen = self.text_language_screen()
        self.assertEqual(self.console_keymaps_from_layouts(), ["br"])
        screen._selected = "es_MX.UTF-8"
        screen.apply()
        self.assertEqual(self.console_keymaps_from_layouts(), ["br", "latam"])
        self.localed.SetVConsoleKeyboard.assert_not_called()

    def test_the_text_installer_in_a_console_loads_the_keymap_of_the_kernel_line(self):
        self.service.set_language("pt_BR.UTF-8")
        self.service.set_vc_keymap("us-acentos")
        self.service.set_keyboard_seen(True)
        self.text_language_screen()
        self.localed.SetVConsoleKeyboard.assert_called_once_with("us-acentos", "", False, False)
        self.assertEqual(self.console_keymaps_from_layouts(), [])

    def test_the_keyboard_of_the_kernel_line_outside_a_running_system(self):
        """--dirinstall and --image: there is no session to change and no localed to ask."""
        self.live.return_value = self.booted.return_value = False
        self.service.set_x_layouts(["br"])
        self.service.set_keyboard_seen(True)
        self.text_language_screen()
        self.assertEqual(self.service.x_layouts, ["br"])
        self.localed.SetX11Keyboard.assert_not_called()

    def test_an_error_of_localed_is_not_hidden(self):
        """Going on would accept passwords typed with another keyboard than the installed system's, and
        nothing would be installed anyway: the first step of the installation asks localed too."""
        self.localed.SetX11Keyboard.side_effect = OSError("localed")
        self.service.set_language("pt_BR.UTF-8")
        with self.assertRaises(OSError):
            self.text_language_screen()
        self.assertEqual((self.service.x_layouts, self.layouts()), (["br"], []))  # they differ
        with self.assertRaises(OSError):
            self.service.get_keyboard_configuration_with_task().run()


if __name__ == "__main__":
    unittest.main()
