# Third-Party Notices

AI Station integrates or references third-party components. The MIT License
applies to the original AI Station code and documentation. Third-party
components retain the terms and notices of their own publishers.

## Workstation releases

The Windows installer and Linux archive contain AI Station setup and
configuration files. Setup obtains external runtimes, clients, container
images, and model weights separately from the sources specified in the
workstation manifests.

| Component | Terms and distribution notes |
| --- | --- |
| n8n | The [Sustainable Use License for the pinned release](https://github.com/n8n-io/n8n/blob/n8n%402.50.15/LICENSE.md) limits redistribution and use. Review [n8n's usage guidance](https://support.n8n.io/article/can-i-use-your-license-for-my-use-case) before offering hosted access, white-labeling, or commercially distributing a bundle with n8n. |
| Open WebUI | Keep the upstream name and logo in the application and follow the [Open WebUI license for the pinned release](https://github.com/open-webui/open-webui/blob/v0.13.5/LICENSE) when distributing or changing branding. |
| Visual Studio Code and Continue | The Microsoft binary has its own [Visual Studio Code terms](https://code.visualstudio.com/license/), including redistribution limits. Keep the Microsoft binary and Marketplace extensions as vendor downloads and preserve their notices. |
| llama.cpp, LiteLLM, ComfyUI and Piper | Review the [llama.cpp](https://github.com/ggml-org/llama.cpp/blob/master/LICENSE), [LiteLLM](https://github.com/BerriAI/litellm/blob/main/LICENSE), [ComfyUI](https://github.com/Comfy-Org/ComfyUI/blob/master/LICENSE), and [Piper](https://github.com/OHF-Voice/piper1-gpl/blob/main/COPYING) licenses before bundling the runtimes, images, or modifications for redistribution. |
| FFmpeg | Check the [FFmpeg legal guidance](https://ffmpeg.org/legal.html) and the terms of the specific vendor build before redistributing FFmpeg or ffprobe. |
| Josefin Sans | The Windows application ships Josefin Sans with its [SIL Open Font License](install/windows/native/fonts/OFL.txt). Keep this notice with the font files. |
| Inno Setup | The Windows package uses Inno Setup. Review the [compiler license](https://github.com/jrsoftware/issrc/blob/main/license.txt) and [commercial licensing policy](https://jrsoftware.org/inno-setup/purchase) before building commercial installers. |

## Managed deployments and models

Other referenced components include:

- Apache Tika, Tesseract OCR and language data, and SearXNG
- PostgreSQL, pgvector, and Redis
- FastAPI, Uvicorn, httpx, faster-whisper, and Hugging Face Hub
- MiniMax, FLUX.2, Qwen, Fish Audio, and third-party model quantizations

Review these terms before downloading or using the corresponding media weights:

- [MiniMax H3](https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE)
  excludes the United States, European Union, United Kingdom, and Republic of
  Korea from its license grant. Check the scope of the grant and applicable
  restrictions for derivatives and quantized weights.
- [FLUX.2-dev](https://huggingface.co/black-forest-labs/FLUX.2-dev/blob/main/LICENSE.md)
  limits use of the model to non-commercial, non-production purposes under its
  standard license. Its output terms are described separately.
- [Fish Audio S2 Pro](https://huggingface.co/fishaudio/s2-pro/blob/main/LICENSE.md)
  requires a separate license for commercial use.
- [MiniMax Music3](https://huggingface.co/MiniMaxAI/MiniMax-Music3/blob/main/LICENSE)
  and [LTX-2.5](https://huggingface.co/Lightricks/LTX-2.5) have their own
  terms for product and service use.

Check the model publisher's license and use terms for the exact weight
revision, quantization, or voice you select. Model terms can also restrict
redistribution, hosted use, or commercial use. A checksum verifies the file
that was obtained. Usage rights come from its license.

Before distributing a complete installation or operating it for others,
review the licenses of every included image, dependency, model, and voice.
Check the terms for any external search or connected service and confirm
that you have permission to use the material you submit to it.

## Product names and logos

Third-party names and marks identify the integrated products and belong to
their respective owners. Review the publisher's branding terms before
reusing its marks in an installer, interface, or promotional material.
