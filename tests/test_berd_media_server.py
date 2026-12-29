import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from unittest.mock import patch

from install.windows.native.berd_media_server import WORKFLOWS, media_job_status, media_status, submit_media_workflow


class ComfyFixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/system_stats":
            payload = {"devices": [], "system": {"absolute_path": "private-path.example"}}
        elif self.path.startswith("/models/"):
            payload = [
                name for requirements in WORKFLOWS.values()
                for name in requirements.get(self.path.removeprefix("/models/"), [])
                if name != "ace_step_1.5_turbo_aio.safetensors"
            ]
        else:
            self.send_error(404)
            return
        body = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


class BerdMediaTests(unittest.TestCase):
    def test_reports_fixed_workflows_without_leaking_backend_stats(self):
        with HTTPServer(("127.0.0.1", 0), ComfyFixture) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                with patch.dict("os.environ", {"HTTP_PROXY": "http://wrong.invalid"}):
                    result = media_status(server.server_port)
            finally:
                server.shutdown()
                thread.join()
        self.assertTrue(result["healthy"])
        self.assertNotIn("private-path.example", str(result))
        workflows = result["workflows"]
        self.assertEqual(set(workflows), set(WORKFLOWS))
        self.assertTrue(workflows["z-image-turbo-text-to-image"]["models_listed"])
        self.assertTrue(workflows["ltx25-text-to-video"]["models_listed"])
        self.assertFalse(workflows["ace-step-1.5-text-to-music"]["models_listed"])
        self.assertEqual(workflows["ace-step-1.5-text-to-music"]["missing_models"], ["ace_step_1.5_turbo_aio.safetensors"])

    def test_rejects_invalid_ports(self):
        for port in (0, 65536, True, "8188"):
            with self.subTest(port=port), self.assertRaises(ValueError):
                media_status(port)

    def test_submission_preserves_pinned_graph(self):
        module = "install.windows.native.berd_media_server"
        prompt_id = "0db0ac17-0833-449c-9af0-5c839b3d709b"
        with patch(f"{module}._request", return_value={"prompt_id": prompt_id}) as request:
            result = submit_media_workflow(8188, "z-image-turbo-text-to-image", "A cup", 37)
        port, route, payload = request.call_args.args
        self.assertEqual((port, route, result["prompt_id"]), (8188, "/prompt", prompt_id))
        prompt = payload["prompt"]
        self.assertEqual(prompt["4"]["inputs"]["text"], "A cup")
        self.assertEqual(prompt["6"]["inputs"]["seed"], 37)
        self.assertEqual(prompt["1"]["inputs"]["unet_name"], "z_image_turbo_nvfp4.safetensors")

    def test_rejects_arbitrary_workflow_and_status_paths(self):
        with patch("install.windows.native.berd_media_server._request") as request:
            with self.assertRaises(ValueError):
                submit_media_workflow(8188, "../another-workflow", "A cup")
            with self.assertRaises(ValueError):
                media_job_status(8188, "../history")
            request.assert_not_called()
