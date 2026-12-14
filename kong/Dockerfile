# Kong data plane with the guardrail-observer plugin family installed.
# The default Kong Gateway base is pinned by tag and digest.
ARG KONG_BASE_IMAGE=kong/kong-gateway:3.10.0.19@sha256:a1ce1bc060c1379a5da26db50a2cd1e43db15efbd79b9dff563f18c6e52df282
FROM python:3.12-slim AS plugins
COPY plugins /src
ARG INSTALL_FIXTURES=1
RUN mkdir /plugins && \
    cp -r /src/guardrail-observer /src/guardrail-observer-tail /src/guardrail-observer-verdicts /plugins/ && \
    for d in /src/gro-probe-*; do \
      if [ -d "$d" ]; then cp -r "$d" /plugins/; fi; \
    done && \
    if [ -d /src/ai-jev-guard ]; then cp -r /src/ai-jev-guard /plugins/; fi && \
    if [ "$INSTALL_FIXTURES" = "1" ]; then \
      cp -r /src/fixture-input-guard /src/fixture-output-guard /plugins/ && \
      for d in /src/*; do \
        if [ -f "$d/.demo-guard" ]; then cp -r "$d" /plugins/ || exit 1; fi; \
      done; \
    fi && \
    find /plugins -name '*.lua' -path '*guardrail*' -exec chmod 0644 {} +

FROM ${KONG_BASE_IMAGE}
COPY --from=plugins --chown=kong:0 /plugins/ /usr/local/share/lua/5.1/kong/plugins/
USER kong

# List the installed plugins in KONG_PLUGINS, then configure plugin instances
# on the desired route. See scripts/attach-to-kong.sh.
