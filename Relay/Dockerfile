FROM python:3.12-slim
WORKDIR /app
COPY server.py .
ENV DB_PATH=/data/relay.db CLIENT_IP_HEADER=Fly-Client-IP PYTHONUNBUFFERED=1
RUN mkdir /data
EXPOSE 8080
# A Fly volume is mounted root-owned: hand it to nobody, then drop root.
CMD ["sh", "-c", "chown nobody:nogroup \"$(dirname \"$DB_PATH\")\" && exec setpriv --reuid=nobody --regid=nogroup --clear-groups python /app/server.py"]
