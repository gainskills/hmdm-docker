# syntax=docker/dockerfile:1
FROM tomcat:10.1-jdk21-temurin-noble

ARG CLIENT_VERSION=6.40
# Supply private URLs at runtime. Retain the optional build argument for public builds.
ARG HMDM_URL=

# Available values of INSTALL_LANGUAGE: en, ru (en by default)
# Supply credentials at runtime. See .env.example.
ENV	INSTALL_LANGUAGE=en \
	DOWNLOAD_CREDENTIALS= \
	HMDM_WAR_SHA256= \
	HMDM_URL=${HMDM_URL} \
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

# Set to 1 to force updating the config files
# If not set, they will be created only if there's no files
	# FORCE_RECONFIGURE=true

# 8080, 8443 are hardcoded in hmdm-docker/tomcat_conf/server.xml
EXPOSE 8080 \
	   8443 \
	   31000

RUN apt-get update -y && apt-get upgrade -y \
	&& apt-get install -y --no-install-recommends aapt wget sed postgresql-client \
	&& apt-get autoremove -y && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /usr/local/tomcat/conf/Catalina/localhost

COPY docker-entrypoint.sh /
COPY update-web-app-docker.sh /opt/hmdm/
COPY templates /opt/hmdm/templates/

ENTRYPOINT ["/docker-entrypoint.sh"]
