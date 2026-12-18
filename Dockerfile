FROM alpine:3.23

RUN apk add --no-cache \
    monitoring-plugins \
    nagios-plugins-all \
    nrpe \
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

ENTRYPOINT ["/entrypoint.sh"]
