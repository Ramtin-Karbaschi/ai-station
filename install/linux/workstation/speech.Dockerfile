FROM python:3.12-slim-bookworm@sha256:632b142d1919e68b62ff253ce73cec78dc0ea7ae7809f096f50e36311ac3d0b2
WORKDIR /opt/ai-station
COPY speech.py /opt/ai-station/speech.py
RUN python -m pip install --no-cache-dir --index-url https://pypi.org/simple piper-tts==1.8.0 fastapi==0.139.2 'uvicorn[standard]==0.40.0'
ENTRYPOINT ["python", "/opt/ai-station/speech.py"]
