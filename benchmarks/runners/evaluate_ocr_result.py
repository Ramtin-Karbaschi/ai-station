#!/usr/bin/env python3
"""Measure page-scoped OCR CER/WER against human-transcribed ground truth."""

from __future__ import annotations

import argparse
import json
import unicodedata
from pathlib import Path


def normalize(text: str) -> str:
    value = unicodedata.normalize("NFKC", text or "")
    value = value.replace("\u200c", " ").replace("\u200f", "")
    return " ".join(value.split())


def edit_distance(reference: list[str], hypothesis: list[str]) -> int:
    previous = list(range(len(hypothesis) + 1))
    for row, expected in enumerate(reference, start=1):
        current = [row]
        for column, observed in enumerate(hypothesis, start=1):
            current.append(
                min(
                    current[-1] + 1,
                    previous[column] + 1,
                    previous[column - 1] + (expected != observed),
                )
            )
        previous = current
    return previous[-1]


def evaluate(structured: dict, ground_truth: dict) -> dict:
    source_pages = int(structured["source"]["pages"])
    if source_pages < 1:
        raise ValueError("structured OCR result must contain at least one source page")

    page_text: dict[int, str] = {}
    duplicates: list[int] = []
    for page in structured["pages"]:
        page_number = int(page["page_number"])
        if page_number in page_text:
            duplicates.append(page_number)
        page_text[page_number] = page.get("text", "")

    expected_page_numbers = set(range(1, source_pages + 1))
    truth_page_numbers = {int(number) for number in ground_truth["pages"]}
    output_page_numbers = set(page_text)
    missing_ground_truth_pages = sorted(expected_page_numbers - truth_page_numbers)
    missing_output_pages = sorted(expected_page_numbers - output_page_numbers)
    unexpected_output_pages = sorted(output_page_numbers - expected_page_numbers)

    page_results = []
    total_char_errors = total_chars = total_word_errors = total_words = 0
    for page_number_text, expected_text in ground_truth["pages"].items():
        page_number = int(page_number_text)
        expected = normalize(expected_text)
        observed = normalize(page_text.get(page_number, ""))
        char_errors = edit_distance(list(expected), list(observed))
        expected_words, observed_words = expected.split(), observed.split()
        word_errors = edit_distance(expected_words, observed_words)
        total_char_errors += char_errors
        total_chars += len(expected)
        total_word_errors += word_errors
        total_words += len(expected_words)
        page_results.append(
            {
                "page": page_number,
                "reference_characters": len(expected),
                "reference_words": len(expected_words),
                "cer": char_errors / max(len(expected), 1),
                "wer": word_errors / max(len(expected_words), 1),
            }
        )
    complete_output = (
        not duplicates
        and not missing_output_pages
        and not unexpected_output_pages
    )
    complete_truth = not missing_ground_truth_pages and truth_page_numbers == expected_page_numbers
    promotion_allowed = complete_output and complete_truth
    return {
        "metric_version": "ai-station.ocr-evaluation.v1",
        "ground_truth_provenance": ground_truth.get("provenance"),
        "evaluated_pages": len(page_results),
        "output_pages": len(page_text),
        "source_pages": source_pages,
        "page_coverage": len(page_results) / max(source_pages, 1),
        "cer": total_char_errors / max(total_chars, 1),
        "wer": total_word_errors / max(total_words, 1),
        "pages": page_results,
        "missing_ground_truth_pages": missing_ground_truth_pages,
        "missing_output_pages": missing_output_pages,
        "unexpected_output_pages": unexpected_output_pages,
        "duplicate_output_pages": sorted(set(duplicates)),
        "promotion_allowed": promotion_allowed,
        "promotion_note": (
            "Complete unique OCR output and full-document human ground truth coverage are required before engineering-citation promotion."
            if not promotion_allowed
            else "Unique OCR output and ground truth cover every source page."
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("structured", type=Path)
    parser.add_argument("ground_truth", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    structured = json.loads(args.structured.read_text(encoding="utf-8"))
    ground_truth = json.loads(args.ground_truth.read_text(encoding="utf-8"))
    result = evaluate(structured, ground_truth)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
