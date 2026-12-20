FROM python:3.12-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app
COPY run.py .

ENV HOST=0.0.0.0
ENV PORT=8765
ENV BAMBUGUARD_DATA_DIR=/data

EXPOSE 8765
VOLUME ["/data"]

CMD ["python", "run.py"]
