# Image holding a pinned Home Assistant, from which scripts/i18n.sh copies Home Assistant's words into the
# device. Nothing built here goes to the device. The integration has its own tooling in its own repository.
#
# Home Assistant is pinned by its test harness: pytest-homeassistant-custom-component X.Y.Z depends on
# exactly one homeassistant release (and one minimum Python). To move to a newer Home Assistant, bump
# the harness version below, then check that its `Requires-Python` still matches the base image.
FROM python:3.14-slim-bookworm

ENV DEBIAN_FRONTEND=noninteractive
# Compilers and headers for the few Home Assistant dependencies that have no wheel for this platform;
# git for pytest plugins and for the repo mounted at its host path (see compose.yaml).
RUN apt-get update && apt-get install -y --no-install-recommends \
        git build-essential libffi-dev libssl-dev \
    && rm -rf /var/lib/apt/lists/*

ARG HA_TEST_HARNESS=0.13.375
# The harness does not pin Home Assistant's Bluetooth library, and a newer major one breaks the tests. Move it
# together with the harness.
ARG HABLUETOOTH=7.2.0
RUN pip install --no-cache-dir \
        "pytest-homeassistant-custom-component==${HA_TEST_HARNESS}" \
        "habluetooth==${HABLUETOOTH}"

RUN mkdir -p /home/dev && chmod 777 /home/dev
ENV HOME=/home/dev \
    MIXPAD_IN_CONTAINER=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0=safe.directory \
    GIT_CONFIG_VALUE_0=*

ARG DOCKERFILE_HASH=unknown
LABEL mixpad.dockerfile="${DOCKERFILE_HASH}"
