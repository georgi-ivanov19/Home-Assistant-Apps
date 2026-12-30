FROM ghcr.io/home-assistant/base:3.24

RUN apk add --no-cache \
    bash \
    curl \
    ffmpeg \
    psmisc \
    python3 \
    py3-pip \
    && pip3 install --no-cache-dir awscli --break-system-packages

# Leaves time to upload the last segment before s6 kills run.sh
ENV S6_KILL_GRACETIME=110000

COPY run.sh /run.sh
RUN chmod +x /run.sh

CMD ["/run.sh"]
