# Synthetic Persian scan benchmark

[The two-page PDF](fixtures/ocr/persian_scan.pdf) contains synthetic warehouse
and water-sample records, rendered as images with Persian text, dates, and
tables. The [fixture source](fixtures/ocr/persian_scan.json) contains the
transcription and the two expected answers and page numbers.

## OCR

Install Poppler (`poppler-utils`) and Tesseract with its Persian language pack
(`tesseract-ocr-fas` on Ubuntu). Run from the repository root.

~~~bash
tesseract --list-langs
python3 benchmarks/runners/evaluate_persian_scan.py --output /tmp/persian-ocr.json
~~~

The runner rasterizes the PDF at 180 dpi, runs Tesseract with the `fas` language
model and page segmentation mode 6, and reports page coverage, character and
word error rates (CER/WER), and whether the two expected numeric strings were
extracted. A zero exit code means both numeric strings matched. Use the error
rates to compare full-page quality.

## Retrieval and page citations

With the general chat profile and embedding service running, set
`AI_STATION_BENCHMARK_API_KEY` to an existing LiteLLM key with access to the
general chat and default embedding models in your shell. Run:

~~~bash
python3 benchmarks/runners/evaluate_persian_scan.py \
  --rag --output /tmp/persian-rag.json
~~~

The runner sends the OCR text and questions to the local LiteLLM API. It ranks
the two pages by embedding cosine similarity and supplies the top page to the
chat model. Each question reports the top-page hit, whether the completion
ran out of output tokens, the exact-answer match, and the page citation
match. Any failed check gives a
nonzero exit code. This benchmark uses direct LiteLLM calls and host
Tesseract. Use the Open WebUI workflows to evaluate product ingestion.

## Regenerate the fixture

The builder needs Pillow with RAQM, ReportLab, and DejaVu Sans. Use the
committed PDF for comparisons across toolchains.

~~~bash
python3 benchmarks/runners/build_persian_scan_fixture.py \
  --font /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf \
  --output /tmp/persian-scan.pdf
~~~
