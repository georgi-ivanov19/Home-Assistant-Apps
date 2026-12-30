FROM ghcr.io/home-assistant/base:3.24

RUN apk add --no-cache \
    bash \
    curl \
    ffmpeg \
    psmisc \
    python3 \
    py3-pip \
    && pip3 install --no-cache-dir awscli --break-system-packages

COPY run.sh /run.sh
RUN chmod +x /run.sh

# Runs without s6, which always waits out its full grace period on stop
ENTRYPOINT []
CMD ["/run.sh"]
