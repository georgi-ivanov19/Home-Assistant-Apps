#!/usr/bin/env bashio
set -e

RTSP_BASE=$(bashio::config 'rtsp_url')
RTSP_USERNAME=$(bashio::config 'rtsp_username')
RTSP_PASSWORD=$(bashio::config 'rtsp_password')
RTSP_URL="${RTSP_BASE/rtsp:\/\//rtsp://$RTSP_USERNAME:$RTSP_PASSWORD@}"
S3_BUCKET=$(bashio::config 's3_bucket')
S3_PREFIX=$(bashio::config 's3_prefix')
S3_REGION=$(bashio::config 's3_region')
SEGMENT_DURATION=$(bashio::config 'segment_duration')
CERT_DIR=$(bashio::config 'cert_dir')
CRED_ENDPOINT=$(bashio::config 'iot_credential_endpoint')
ROLE_ALIAS=$(bashio::config 'iot_role_alias')
THING_NAME=$(bashio::config 'iot_thing_name')
RESTART_DELAY=$(bashio::config 'restart_delay')
MAX_STORAGE_MB=$(bashio::config 'max_segment_storage_mb')

SEGMENT_DIR="/tmp/rtsp-segments"

mkdir -p "$SEGMENT_DIR"

fetch_credentials() {
  curl -sS --fail --max-time 20 \
    --cert "$CERT_DIR/certificate.pem" \
    --key "$CERT_DIR/private.key" \
    --cacert "$CERT_DIR/root-ca.pem" \
    "https://$CRED_ENDPOINT/role-aliases/$ROLE_ALIAS/credentials" \
    -H "x-amzn-iot-thingname: $THING_NAME"
}

export_credentials() {
  local CREDS
  if ! CREDS=$(fetch_credentials); then
    echo "WARNING: Could not fetch AWS credentials, will retry"
    return 1
  fi
  export AWS_ACCESS_KEY_ID=$(echo "$CREDS" | python3 -c "import sys,json; print(json.load(sys.stdin)['credentials']['accessKeyId'])")
  export AWS_SECRET_ACCESS_KEY=$(echo "$CREDS" | python3 -c "import sys,json; print(json.load(sys.stdin)['credentials']['secretAccessKey'])")
  export AWS_SESSION_TOKEN=$(echo "$CREDS" | python3 -c "import sys,json; print(json.load(sys.stdin)['credentials']['sessionToken'])")
  CRED_EXPIRY=$(echo "$CREDS" | python3 -c "import sys,json; print(json.load(sys.stdin)['credentials']['expiration'])")
  echo "Credentials fetched, expire at $CRED_EXPIRY"
}

# ffmpeg includes the full camera URL in its messages
redact_login() {
  while IFS= read -r line; do
    echo "${line//"$RTSP_USERNAME:$RTSP_PASSWORD@"/}"
  done
}

start_ffmpeg() {
  ffmpeg \
    -hide_banner \
    -loglevel warning \
    -nostdin \
    -f rtsp \
    -rtsp_transport tcp \
    -buffer_size 1024000 \
    -use_wallclock_as_timestamps 1 \
    -i "$RTSP_URL" \
    -c:v copy \
    -c:a aac \
    -avoid_negative_ts make_zero \
    -f segment \
    -segment_time "$SEGMENT_DURATION" \
    -segment_format mp4 \
    -reset_timestamps 1 \
    -strftime 1 \
    "$SEGMENT_DIR/%Y%m%d_%H%M%S.mp4" > >(redact_login) 2>&1 &
  FFMPEG_PID=$!
  echo "Started ffmpeg with PID $FFMPEG_PID"
}

segment_dir_size_mb() {
  du -sm "$SEGMENT_DIR" 2>/dev/null | awk '{print $1}'
}

purge_oldest_segments() {
  local usage
  usage=$(segment_dir_size_mb)
  if (( usage > MAX_STORAGE_MB )); then
    echo "WARNING: Segment storage ${usage} MB exceeds limit ${MAX_STORAGE_MB} MB, purging oldest files"
    for f in $(ls -t "$SEGMENT_DIR"/*.mp4 2>/dev/null | tail -n +2 | tac); do
      fuser -s "$f" 2>/dev/null && continue
      echo "Purging unuploaded segment: $(basename "$f")"
      rm -f "$f"
      usage=$(segment_dir_size_mb)
      if (( usage <= MAX_STORAGE_MB )); then
        break
      fi
    done
  fi
}

upload_segments() {
  for f in "$SEGMENT_DIR"/*.mp4; do
    [ -f "$f" ] || continue
    fuser -s "$f" 2>/dev/null && continue
    FNAME=$(basename "$f" .mp4)
    YEAR=${FNAME:0:4}
    MONTH=${FNAME:4:2}
    DAY=${FNAME:6:2}
    HOUR=${FNAME:9:2}
    S3_KEY="$S3_PREFIX/$YEAR/$MONTH/$DAY/$HOUR/$FNAME.mp4"
    aws s3 cp "$f" "s3://$S3_BUCKET/$S3_KEY" \
      --region "$S3_REGION" \
      --no-progress \
      && rm "$f" \
      && echo "Uploaded $S3_KEY"
  done
}

stop_recording() {
  trap '' TERM INT
  echo "Stopping, uploading the last segment"
  kill -TERM "$FFMPEG_PID" 2>/dev/null || true
  wait "$FFMPEG_PID" || true
  upload_segments
  exit 0
}

LAST_REFRESH=0
start_ffmpeg
trap stop_recording TERM INT

while true; do
  if ! kill -0 "$FFMPEG_PID" 2>/dev/null; then
    echo "ffmpeg exited, restarting in ${RESTART_DELAY}s..."
    sleep "$RESTART_DELAY"
    start_ffmpeg
  fi

  NOW=$(date +%s)
  if (( NOW - LAST_REFRESH > 3000 )); then
    if export_credentials; then
      LAST_REFRESH=$NOW
    fi
  fi

  purge_oldest_segments
  if [ -n "${AWS_SESSION_TOKEN:-}" ]; then
    upload_segments
  fi
  # A background sleep lets a stop interrupt it
  sleep 10 &
  wait $! || true
done
