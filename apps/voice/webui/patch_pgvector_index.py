#!/usr/bin/env python3
"""Add a fail-closed exact-scan mode for oversized halfvec columns."""
from __future__ import annotations

import argparse
from pathlib import Path


def _replace_once(source: str, anchor: str, replacement: str, label: str) -> str:
    count = source.count(anchor)
    if count != 1:
        raise ValueError(f"{label} anchor expected exactly once; found {count}")
    return source.replace(anchor, replacement, 1)


def patch_sources(config: str, pgvector: str) -> tuple[str, str]:
    config = _replace_once(
        config,
        "if PGVECTOR_INDEX_METHOD not in ('ivfflat', 'hnsw', ''):",
        "if PGVECTOR_INDEX_METHOD not in ('ivfflat', 'hnsw', 'exact', ''):",
        "PGVECTOR_INDEX_METHOD validation",
    )
    default_method = (
        "        if PGVECTOR_INDEX_METHOD:\n"
        "            index_method = PGVECTOR_INDEX_METHOD\n"
        "            log.info(\n"
        "                \"Using vector index method '%s' from PGVECTOR_INDEX_METHOD.\",\n"
        "                index_method,\n"
        "            )"
    )
    exact_method = (
        "        if PGVECTOR_INDEX_METHOD == 'exact' and USE_HALFVEC and VECTOR_LENGTH > 4000:\n"
        "            log.info(\n"
        "                'HALFVEC dimensions exceed the ANN index limit; using exact cosine scans without an ANN index.'\n"
        "            )\n"
        "            return 'exact', ''\n"
        "        if PGVECTOR_INDEX_METHOD and PGVECTOR_INDEX_METHOD != 'exact':\n"
        "            index_method = PGVECTOR_INDEX_METHOD\n"
        "            log.info(\n"
        "                \"Using vector index method '%s' from PGVECTOR_INDEX_METHOD.\",\n"
        "                index_method,\n"
        "            )"
    )
    pgvector = _replace_once(pgvector, default_method, exact_method, "vector index method selection")

    existing_method = "        existing_method = self._extract_index_method(existing_index_def)"
    exact_index_skip = (
        "        if index_method == 'exact':\n"
        "            if existing_index_def:\n"
        "                log.info(\n"
        "                    \"Exact cosine scans selected; leaving existing vector index '%s' unchanged.\",\n"
        "                    index_name,\n"
        "                )\n"
        "            else:\n"
        "                log.info(\n"
        "                    \"Exact cosine scans selected; no ANN index will be created for this vector width.\"\n"
        "                )\n"
        "            return\n\n"
    )
    pgvector = _replace_once(
        pgvector,
        existing_method,
        exact_index_skip + existing_method,
        "exact index skip",
    )
    iterative_setting = "        if PGVECTOR_ITERATIVE_SCAN == 'off':\n            return None"
    pgvector = _replace_once(
        pgvector,
        iterative_setting,
        "        if index_method == 'exact':\n            return None\n" + iterative_setting,
        "exact iterative-scan skip",
    )
    return config, pgvector


def patch_tree(package: Path) -> None:
    config_path = package / "config.py"
    pgvector_path = package / "retrieval" / "vector" / "dbs" / "pgvector.py"
    config = config_path.read_text(encoding="utf-8")
    pgvector = pgvector_path.read_text(encoding="utf-8")
    patched_config, patched_pgvector = patch_sources(config, pgvector)
    config_path.write_text(patched_config, encoding="utf-8")
    pgvector_path.write_text(patched_pgvector, encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("open_webui_package", type=Path)
    args = parser.parse_args()
    patch_tree(args.open_webui_package)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
