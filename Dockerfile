FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

LABEL com.github.actions.name="Git Mirror" \
      com.github.actions.description="Mirror a public or private repository. Compatible with LFS." \
      com.github.actions.icon="git-branch" \
      com.github.actions.color="purple" \
      maintainer="@Omikorin" \
      org.opencontainers.image.title="Git Mirror" \
      org.opencontainers.image.description="Mirror a public or private repository. Compatible with LFS." \
      org.opencontainers.image.url="https://github.com/Omikorin/git-mirror" \
      org.opencontainers.image.source="https://github.com/Omikorin/git-mirror" \
      org.opencontainers.image.licenses="ISC"

RUN apk update && apk upgrade && \
    apk add --no-cache git git-lfs openssh && \
    git lfs install

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
