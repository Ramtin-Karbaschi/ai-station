#!/usr/bin/env python3
"""Reproduce synthetic Persian scan metrics and optionally probe local retrieval."""

from __future__ import annotations

import argparse
from contextlib import closing
import hashlib
import http.client
import json
import math
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

from evaluate_ocr_result import evaluate


FIXTURE = Path(__file__).resolve().parents[1] / "fixtures" / "ocr" / "persian_scan.json"
EMBEDDING_MODEL = "Qwen3-Embedding-8B-Q4_K_M"
CHAT_MODEL = "Qwen3.8-27B-UD-Q4_K_M"
NUMBERS = str.maketrans(
    "\u06f0\u06f1\u06f2\u06f3\u06f4\u06f5\u06f6\u06f7\u06f8\u06f9"
    "\u0660\u0661\u0662\u0663\u0664\u0665\u0666\u0667\u0668\u0669",
    "01234567890123456789",
)


def numeric_text(value: str) -> str:
    return value.translate(NUMBERS).replace("\u200e", "").replace("\u200f", "")


def read_pages(pdf: Path, count: int) -> list[str]:
    with TemporaryDirectory(prefix="ai-station-persian-scan-") as directory:
        prefix = Path(directory) / "page"
        subprocess.run(["pdftoppm", "-r", "180", "-png", str(pdf), str(prefix)], check=True, timeout=30)
        images = sorted(prefix.parent.glob("page-*.png"))
        if len(images) != count:
            raise ValueError(f"Expected {count} PDF pages, rendered {len(images)}.")
        return [
            subprocess.run(
                ["tesseract", str(image), "stdout", "-l", "fas", "--psm", "6"],
                check=True, capture_output=True, text=True, timeout=30,
            ).stdout
            for image in images
        ]


def local_request(path: str, payload: dict, key: str) -> dict:
    with closing(http.client.HTTPConnection("127.0.0.1", 4000, timeout=75)) as connection:
        connection.request(
            "POST", path, json.dumps(payload),
            {"Authorization": f"Bearer {key}", "Content-Type": "application/json"},
        )
        response = connection.getresponse()
        if response.status != 200:
            raise RuntimeError(f"LiteLLM {path} returned HTTP {response.status}.")
        return json.load(response)


def cosine(left: list[float], right: list[float]) -> float:
    denominator = math.hypot(*left) * math.hypot(*right)
    if not denominator:
        raise ValueError("LiteLLM returned an empty or zero embedding.")
    return sum(a * b for a, b in zip(left, right, strict=True)) / denominator


def retrieve_and_answer(pages: list[str], checks: list[dict], key: str) -> list[dict]:
    answer_inputs = [check["question"] for check in checks]
    response = local_request(
        "/v1/embeddings", {"model": EMBEDDING_MODEL, "input": pages + answer_inputs}, key
    )
    vectors = [row["embedding"] for row in sorted(response["data"], key=lambda row: row["index"])]
    if len(vectors) != len(pages) + len(checks):
        raise ValueError("LiteLLM returned the wrong number of embeddings.")
    results = []
    for check, query in zip(checks, vectors[len(pages):], strict=True):
        index = max(range(len(pages)), key=lambda candidate: cosine(vectors[candidate], query))
        page = index + 1
        response = local_request("/v1/chat/completions", {
            "model": CHAT_MODEL,
            "temperature": 0,
            "reasoning_effort": "low",
            "max_tokens": 1024,
            "messages": [
                {"role": "system", "content": (
                    'Use only the supplied OCR evidence. Respond with JSON {"answer":"...",'
                    '"page":1}, citing the supplied page number. Use an empty answer if unsure.'
                )},
                {"role": "user", "content": f"Page {page}\n{pages[index]}\n\n{check['question']}"},
            ],
        }, key)
        choice = response["choices"][0]
        content = str(choice["message"].get("content") or "").strip()
        content = re.sub(r"^\x60{3}(?:json)?\s*|\s*\x60{3}$", "", content)
        try:
            payload = json.loads(content)
        except json.JSONDecodeError:
            payload = {}
        if not isinstance(payload, dict):
            payload = {}
        expected = numeric_text(check["text"])
        observed = numeric_text(str(payload.get("answer", ""))).strip()
        results.append({
            "expected_page": check["page"],
            "retrieved_page": page,
            "retrieval_hit": page == check["page"],
            "truncated": choice.get("finish_reason") == "length",
            "answer_correct": observed == expected,
            "citation_correct": payload.get("page") == check["page"],
        })
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--rag", action="store_true", help="Probe LiteLLM using AI_STATION_BENCHMARK_API_KEY")
    args = parser.parse_args()
    key = os.environ.get("AI_STATION_BENCHMARK_API_KEY", "")
    if args.rag and not key:
        parser.error("--rag requires AI_STATION_BENCHMARK_API_KEY")
    source = json.loads(FIXTURE.read_text(encoding="utf-8"))
    pdf = FIXTURE.with_suffix(".pdf")
    shapes = source["pages"]
    pages = read_pages(pdf, len(shapes))
    expected_pages = {
        str(number): "\n".join(
            [page["title"], *page["text"], " ".join(page["headers"]),
             *(" ".join(row) for row in page["rows"])]
        )
        for number, page in enumerate(shapes, 1)
    }
    extraction = evaluate(
        {"source": {"pages": len(shapes)},
         "pages": [{"page_number": number, "text": page} for number, page in enumerate(pages, 1)]},
        {"pages": expected_pages, "provenance": source["provenance"]},
    )
    checks = [
        {"page": check["page"],
         "matched": bool(re.search(
             r"(?<!\d)" + re.escape(numeric_text(check["text"])) + r"(?!\d)",
             numeric_text(pages[check["page"] - 1]),
         ))}
        for check in source["checks"]
    ]
    results = {
        "fixture_sha256": hashlib.sha256(pdf.read_bytes()).hexdigest(),
        "ocr_engine": "Tesseract fas, psm 6, 180 dpi",
        "extraction": extraction,
        "numeric_checks": checks,
    }
    passed = all(check["matched"] for check in checks)
    if args.rag:
        rag_checks = retrieve_and_answer(pages, source["checks"], key)
        results["rag"] = {
            "embedding_model": EMBEDDING_MODEL, "chat_model": CHAT_MODEL, "checks": rag_checks,
        }
        passed &= all(
            row["retrieval_hit"] and not row["truncated"]
            and row["answer_correct"] and row["citation_correct"]
            for row in rag_checks
        )
    args.output.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    print(f"Persian scan report written to {args.output}")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
