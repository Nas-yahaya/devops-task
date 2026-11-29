#using slim variant of python image to reduce the size of the image, app doesnt need much
FROM python:3.13-slim AS builder
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
#copy requirements to a separate layer to leverage docker cache
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

FROM python:3.13-slim
ENV PATH="/opt/venv/bin:$PATH" PYTHONUNBUFFERED=1
COPY --from=builder /opt/venv /opt/venv
WORKDIR /app
COPY helloapp/ ./helloapp/
#Run as non-root user for security reasons and dedicated ID to avoid collisions with other users in the container, not necessary but good practice
USER 65534
EXPOSE 8080
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "2", "--access-logfile", "-", "--no-control-socket", "helloapp.app:app"]
