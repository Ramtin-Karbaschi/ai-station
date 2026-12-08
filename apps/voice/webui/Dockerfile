FROM ghcr.io/open-webui/open-webui@sha256:e0dc5a8bf5c71cadf339d1e7b9408b357da75fb2854f82cad57a1609fadf2a22

COPY patch_compiled.py patch_research_backend.py patch_sso_backend.py patch_audio_router.py patch_pgvector_index.py patch_model_discovery.py /tmp/station-patches/
COPY patch_tether_browser_permissions.py /tmp/station-patches/
COPY patch_model_picker.py /tmp/station-patches/
COPY patch_computer_use.py /tmp/station-patches/
COPY patch_browser_tab_management.py /tmp/station-patches/
COPY patch_desktop_crop.py /tmp/station-patches/
COPY station_desktop_crop.py /app/backend/open_webui/utils/station_desktop_crop.py
COPY station_sso_audit.py /app/backend/open_webui/utils/station_sso_audit.py
COPY station_silence.py /app/backend/open_webui/utils/station_silence.py

RUN python /tmp/station-patches/patch_compiled.py \
      --input /app/build/_app/immutable/chunks/B1EqPYAs.js \
      --output /tmp/station_call.js \
    && mv /tmp/station_call.js /app/build/_app/immutable/chunks/B1EqPYAs.js \
    && python /tmp/station-patches/patch_research_backend.py /app/backend/open_webui \
    && python /tmp/station-patches/patch_model_discovery.py /app/backend/open_webui/routers/openai.py \
    && python /tmp/station-patches/patch_tether_browser_permissions.py /app/backend/open_webui/utils/tool_permissions.py \
    && python /tmp/station-patches/patch_model_picker.py /app/build \
    && python /tmp/station-patches/patch_computer_use.py /app/backend/open_webui \
    && python /tmp/station-patches/patch_browser_tab_management.py /app/backend/open_webui/utils/tools.py \
    && python /tmp/station-patches/patch_desktop_crop.py /app/backend/open_webui/utils/tools.py \
    && python /tmp/station-patches/patch_sso_backend.py /app/backend/open_webui \
    && python -m py_compile /app/backend/open_webui/utils/oauth.py \
    && python /tmp/station-patches/patch_pgvector_index.py /app/backend/open_webui \
    && python -m py_compile /app/backend/open_webui/config.py /app/backend/open_webui/retrieval/vector/dbs/pgvector.py \
    && python /tmp/station-patches/patch_audio_router.py \
      --input /app/backend/open_webui/routers/audio/__init__.py \
      --output /tmp/audio.py \
    && mv /tmp/audio.py /app/backend/open_webui/routers/audio/__init__.py \
    && python -m py_compile /app/backend/open_webui/routers/audio/__init__.py \
    && rm -r /tmp/station-patches
