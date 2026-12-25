FROM alpine:3.25

RUN apk add --no-cache \
    monitoring-plugins \
    nagios-plugins-all \
    nrpe \
    nrpe-plugin \
    perl \
    perl-class-accessor \
    perl-config-tiny \
    perl-params-validate \
    sudo \
    python3 \
    ruby \
    bash \
    skopeo \
    && apk add --no-cache --virtual .cpan-build perl-app-cpanminus make \
    && cpanm --notest Monitoring::Plugin@0.40 \
    && apk del .cpan-build \
    && rm -rf /root/.cpanm \
    && echo 'nagios ALL=(ALL) NOPASSWD: /usr/lib/monitoring-plugins/*' >> /etc/sudoers \
    && echo 'Defaults: nagios !requiretty' >> /etc/sudoers

COPY check_* /usr/lib/monitoring-plugins/
RUN chmod +x /usr/lib/monitoring-plugins/check_*

COPY nrpe.cfg /etc/nrpe.cfg
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

EXPOSE 5666

# check_nrpe exits 2 or 3 on failure, Docker only accepts 0 or 1
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --start-interval=5s --retries=3 \
    CMD /usr/lib/nagios/plugins/check_nrpe -H 127.0.0.1 -t 5 || exit 1

ENTRYPOINT ["/entrypoint.sh"]
