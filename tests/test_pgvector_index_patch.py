from __future__ import annotations

import unittest
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from apps.voice.webui import patch_pgvector_index as patch


CONFIG = """PGVECTOR_INDEX_METHOD = os.getenv('PGVECTOR_INDEX_METHOD', '').strip().lower()
if PGVECTOR_INDEX_METHOD not in ('ivfflat', 'hnsw', ''):
    PGVECTOR_INDEX_METHOD = ''
"""

PGVECTOR = """    def _vector_index_configuration(self):
        if PGVECTOR_INDEX_METHOD:
            index_method = PGVECTOR_INDEX_METHOD
            log.info(
                "Using vector index method '%s' from PGVECTOR_INDEX_METHOD.",
                index_method,
            )
        elif USE_HALFVEC:
            index_method = 'hnsw'
        else:
            index_method = 'ivfflat'
        return index_method, ''

    def _ensure_vector_index(self):
        existing_index_def = lookup_index()
        existing_method = self._extract_index_method(existing_index_def)
        if not existing_index_def:
            create_index()

    def _iterative_scan_setting(self, index_method):
        if PGVECTOR_ITERATIVE_SCAN == 'off':
            return None
        return f'SET LOCAL {index_method}.iterative_scan'

    def search(self):
        return DocumentChunk.vector.cosine_distance(query)
"""


class PgvectorIndexPatchTests(unittest.TestCase):
    def test_exact_mode_skips_only_oversized_halfvec_ann_index(self) -> None:
        config, pgvector = patch.patch_sources(CONFIG, PGVECTOR)
        self.assertIn("('ivfflat', 'hnsw', 'exact', '')", config)
        self.assertIn("PGVECTOR_INDEX_METHOD == 'exact' and USE_HALFVEC and VECTOR_LENGTH > 4000", pgvector)
        self.assertIn("if index_method == 'exact':", pgvector)
        self.assertIn("no ANN index will be created", pgvector)
        self.assertIn("leaving existing vector index", pgvector)
        self.assertIn("if index_method == 'exact':\n            return None", pgvector)
        self.assertIn("elif USE_HALFVEC:", pgvector)
        self.assertIn("index_method = 'ivfflat'", pgvector)
        self.assertIn("DocumentChunk.vector.cosine_distance(query)", pgvector)

    def test_patch_fails_closed_when_pinned_source_anchor_changes(self) -> None:
        with self.assertRaisesRegex(ValueError, "PGVECTOR_INDEX_METHOD validation anchor"):
            patch.patch_sources(CONFIG.replace("'hnsw'", "'changed'", 1), PGVECTOR)
        with self.assertRaisesRegex(ValueError, "exact index skip anchor"):
            patch.patch_sources(CONFIG, PGVECTOR.replace("existing_method =", "changed_method =", 1))


if __name__ == "__main__":
    unittest.main()
