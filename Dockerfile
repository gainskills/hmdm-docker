# syntax=docker/dockerfile:1
FROM tomcat:10.1-jdk21-temurin-noble

# Android launcher version, independent of the server ZIP.
ARG CLIENT_VERSION=6.40

# Runtime defaults. Supply credentials and the server ZIP settings at startup.
# INSTALL_LANGUAGE selects English (en) or Russian (ru) initialization templates.
# FORCE_RECONFIGURE=true regenerates saved configuration on each startup.
ENV	INSTALL_LANGUAGE=en \
	CLIENT_VERSION=${CLIENT_VERSION} \
	SQL_HOST=localhost \
	SQL_PORT=5432 \
	SQL_BASE=hmdm \
	SQL_USER=hmdm \
	ADMIN_EMAIL=info@h-mdm.com \
	PROTOCOL=https \
	HTTPS_LETSENCRYPT=true \
	HTTPS_CERT_PATH= \
	HTTPS_CERT=cert.pem \
	HTTPS_FULLCHAIN=fullchain.pem \
	HTTPS_PRIVKEY=privkey.pem \
	MQTT_SERVER_URI=tcp://0.0.0.0:31000

# HTTP and HTTPS connectors in templates/conf/server_template.xml,
# followed by the default embedded MQTT port.
EXPOSE 8080 \
	   8443 \
	   31000

RUN apt-get update -y && apt-get upgrade -y \
	&& apt-get install -y --no-install-recommends aapt wget sed postgresql-client python3 \
	&& apt-get autoremove -y && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /usr/local/tomcat/conf/Catalina/localhost

# Load only the active release's dependencies alongside Tomcat's own JARs.
RUN grep -q '^common.loader=' conf/catalina.properties \
    && sed -i '/^common.loader=/s|$|,"${catalina.base}/hmdm-current/lib/*.jar"|' conf/catalina.properties
COPY docker-entrypoint.sh /
COPY update-web-app-docker.sh deploy-release.py prepare-templates.py healthcheck.py /opt/hmdm/
COPY templates /opt/hmdm/templates/

HEALTHCHECK --interval=30s --timeout=10s --start-period=120s --retries=3 \
    CMD ["python3", "/opt/hmdm/healthcheck.py"]

ENTRYPOINT ["/docker-entrypoint.sh"]
