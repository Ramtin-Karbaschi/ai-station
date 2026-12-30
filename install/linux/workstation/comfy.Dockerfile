FROM python:3.12-slim-bookworm@sha256:632b142d1919e68b62ff253ce73cec78dc0ea7ae7809f096f50e36311ac3d0b2

ARG COMFYUI_REF=4da9e2dbead52fc1e68beae33fe3d7ad63b63241
ARG COMFYUI_SHA256=b8dd3d9a83d5cd583f61ec7c87a347298dc2182df0a1e4ef2c5db84d28cacd8c
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates libgl1 libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /opt/ComfyUI \
    && curl -fsSL "https://codeload.github.com/Comfy-Org/ComfyUI/tar.gz/${COMFYUI_REF}" -o /tmp/comfy.tar.gz \
    && echo "${COMFYUI_SHA256}  /tmp/comfy.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/comfy.tar.gz -C /opt/ComfyUI --strip-components=1 \
    && rm /tmp/comfy.tar.gz

WORKDIR /opt/ComfyUI
ARG TORCH_INDEX=https://download.pytorch.org/whl/cpu
RUN pip install --no-cache-dir --index-url "$TORCH_INDEX" torch==2.9.1 torchvision==0.24.1 torchaudio==2.9.1 \
    && pip install --no-cache-dir -r requirements.txt \
    && mkdir -p output user \
    && chown -R 1000:1000 /opt/ComfyUI

USER 1000:1000
CMD ["python", "main.py", "--cpu", "--listen", "0.0.0.0", "--port", "8188", "--disable-auto-launch"]
