FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09

RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates iproute2 iputils-arping ndisc6 \
  && rm -rf /var/lib/apt/lists/*

ARG TARGETARCH
COPY --chmod=0555 linux/${TARGETARCH}/gruezi /usr/local/bin/gruezi

ENTRYPOINT ["/usr/local/bin/gruezi"]
