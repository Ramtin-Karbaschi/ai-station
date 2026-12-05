# Open WebUI 0.13.5 image patches

`patch_compiled.py`, `patch_sso_backend.py`, and `patch_pgvector_index.py`
are fail-closed build-time patches for the pinned Open WebUI 0.13.5 image.
They do not modify a running container or require a full frontend rebuild.

Recognized commands are exact standalone transcripts after normalization:

- `end the call`
- `hang up`
- `\u067e\u0627\u06cc\u0627\u0646 \u0645\u06a9\u0627\u0644\u0645\u0647`
- `\u062a\u0645\u0627\u0633 \u0631\u0627 \u0642\u0637\u0639 \u06a9\u0646`
- `\u0642\u0637\u0639 \u062a\u0645\u0627\u0633`

Substring matches are rejected, so a sentence such as "do not end the call"
remains an ordinary prompt. The command is evaluated only after server
transcription of the user's recording; assistant playback is never parsed.
Normal calls use automatic STT detection with no call-specific language menu
or persisted browser language preference. The optional API language field
remains available to other clients.
The existing native cleanup (`stopAudioStream`, `stopVideoStream`,
`showCallOverlay=false`, `dispatch('close')`) is reused by the spoken path.

## Apply and verify

```bash
python3 apps/voice/webui/patch_compiled.py \
  --input /path/to/B1EqPYAs.js \
  --output /path/to/B1EqPYAs.spoken-hangup.js
node --check /path/to/B1EqPYAs.spoken-hangup.js
```

The public base image is pinned in `Dockerfile` to
`ghcr.io/open-webui/open-webui@sha256:e0dc5a8bf5c71cadf339d1e7b9408b357da75fb2854f82cad57a1609fadf2a22`.
Its CallOverlay chunk is `B1EqPYAs.js`, SHA-256
`29d6b2a2e76eff38c3bd7602c006459ed8d19c405eeaa06b28da52b81347e31c`.
The tool verifies this checksum and the expected anchors before writing output.
It preserves native voice interruption as an explicit user setting; when no preference
exists, playback interruption remains disabled to prevent assistant audio recapture.

## OIDC callback patch

`patch_sso_backend.py` targets the pinned image's `open_webui/utils/oauth.py`
(base SHA-256 `526168f363994691c02d35ee19e505d097186add356d3f790c9c7e1e2f9b5e2a`).
It requires each expected anchor exactly once and parses the result before the
image build can continue. The callback rejects missing or unmapped Station role
claims, grants Open WebUI admin only to the configured Station Admin group, and
never promotes an OAuth user because that account happens to be the only user.
The local password operator remains independent of OAuth. An audit-write failure
also denies the callback. Token responses, claims, and exception details are
removed from OAuth error logs.

## Exact cosine for oversized halfvec

`patch_pgvector_index.py` adds the `PGVECTOR_INDEX_METHOD=exact` setting to
the pinned backend. With halfvec dimensions above 4000, startup skips ANN
index creation and iterative-scan settings; retrieval still orders by the
full-width cosine-distance expression. Existing indexes are left unchanged.
At widths that fit the upstream ANN limits, the setting falls back to the
upstream HNSW or IVFFlat choice. Every patch anchor must match once or the
image build fails.

No new service or frontend is required. In a derived image build, run the
patch after frontend assets are produced and replace only the verified chunk
in the image layer. Point the existing `open-webui` service at that derived
image; do not write into the live data volume. The native End call button is
the fallback.
