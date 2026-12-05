import hashlib
import unittest

from apps.voice.webui import patch_compiled as patch


class CompiledPatchTests(unittest.TestCase):
    def patch_fixture(self, interruption_count=2, missing_anchor=""):
        pieces = (
            patch.STATE,
            patch.HANDLER,
            patch.TRANSCRIPTION,
            patch.END_CALL,
            patch.ROOT,
        )
        fixture = "\n".join(
            [piece for piece in pieces if piece != missing_anchor]
            + ["voiceInterruption??!1"] * interruption_count
        )
        return patch.patch_text(
            fixture,
            expected_sha256=hashlib.sha256(fixture.encode()).hexdigest(),
        )

    def test_fails_closed_on_unknown_bundle(self):
        with self.assertRaisesRegex(ValueError, "unexpected Open WebUI chunk"):
            patch.patch_text("not the pinned bundle")

    def test_replacements_preserve_native_close_and_opt_in_interruption(self):
        result = self.patch_fixture()
        self.assertIn(patch.STATE_PATCH, result)
        self.assertIn(patch.HANDLER_PATCH, result)
        self.assertIn(patch.ROOT_PATCH, result)
        self.assertIn('await Ue(),await He()', result)
        self.assertIn('Oo.set(!1),F("close")', result)
        self.assertIn('if(stationHangups.has(stationNormalize(Qe.text)))', result)
        self.assertIn('im(localStorage.token,xt).catch', result)
        self.assertNotIn('audio?.stt?.language', result)
        self.assertNotIn('stt-language.v1', result)
        self.assertNotIn('station-call-language-control', result)
        self.assertIn('if(!d()||e(xe)||stationCallClosing)return', result)
        self.assertEqual(result.count("voiceInterruption??!1"), 2)

    def test_refuses_changed_interruption_structure(self):
        with self.assertRaisesRegex(ValueError, "interruption gates"):
            self.patch_fixture(interruption_count=1)

    def test_refuses_missing_native_close_anchor(self):
        with self.assertRaisesRegex(ValueError, "exactly one compiled anchor"):
            self.patch_fixture(missing_anchor=patch.END_CALL)
