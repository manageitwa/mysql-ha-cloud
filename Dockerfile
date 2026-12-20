ARG MYSQL_VERSION=8.4.13.1

# ---- Builder: compile Python dependencies only ----
FROM mysql:${MYSQL_VERSION}-oracle AS pybuild
SHELL ["/bin/bash", "-c"]

ENV PYTHONUSERBASE=/cluster/.prefix
RUN microdnf install -y --nodocs --setopt=install_weak_deps=0 python3.14-devel python3.14-pip gcc && \
    microdnf clean all

COPY requirements.txt .
RUN python3.14 -m pip install --no-cache-dir --user -r requirements.txt

# ---- Final image ----
FROM mysql:${MYSQL_VERSION}-oracle

ENV MYSQL_VERSION=${MYSQL_VERSION}
SHELL ["/bin/bash", "-c"]

RUN \
    # Install dependencies
    microdnf install -y --nodocs --setopt=install_weak_deps=0 \
        libev \
        lz4 \
        # ProxySQL requires Perl. Only the interpreter is installed, as the full perl package also
        # pulls in development tools and another version of Python.
        perl-interpreter \
        perl-DBI \
        perl-DBD-MySQL \
        procps \
        python3.14 \
        rsync \
        unzip \
        wget && \
    # Install Percona XtraBackup, verifying that it is signed with Percona's packaging key. The key's
    # fingerprint is pinned, and _pkgverify_level makes rpm reject an unsigned package.
    wget https://repo.percona.com/yum/PERCONA-PACKAGING-KEY -O /tmp/percona.asc && \
    gpg --show-keys --with-colons /tmp/percona.asc | grep -q "^fpr:::::::::4D1BB29D63D98E422B2113B19334A25F8507EFA5:$" && \
    rpm --import /tmp/percona.asc && \
    wget https://downloads.percona.com/downloads/Percona-XtraBackup-8.4/Percona-XtraBackup-8.4.0-8/binary/redhat/9/x86_64/percona-xtrabackup-84-8.4.0-8.1.el9.x86_64.rpm -O /tmp/xtrabackup.rpm && \
    rpm -i --define "_pkgverify_level all" /tmp/xtrabackup.rpm && \
    rm /tmp/xtrabackup.rpm /tmp/percona.asc && \
    # Install Consul CLI
    wget https://releases.hashicorp.com/consul/1.22.7/consul_1.22.7_linux_amd64.zip -O /tmp/consul.zip && \
    echo "fe25cecd8dd3552a8e5b0941cde1d79bb6004eac384aa45679dd1398f947201d /tmp/consul.zip" | sha256sum -c && \
    unzip /tmp/consul.zip -d /usr/local/bin && \
    rm /usr/local/bin/LICENSE.txt && \
    rm /tmp/consul.zip && \
    # Install ProxySQL
    wget https://github.com/sysown/proxysql/releases/download/v3.1.14/proxysql-3.1.14-1-centos9.x86_64.rpm -O /tmp/proxysql.rpm && \
    echo "cbb6a11a98a4e0a33b7fd0d773fe670ff0d55ab2bb05fbb17d449e580284be89   /tmp/proxysql.rpm" | sha256sum -c && \
    rpm -i /tmp/proxysql.rpm && \
    rm /tmp/proxysql.rpm && \
    # Create directories for Cluster Manager and snapshot
    mkdir /snapshots && \
    mkdir /cluster && \
    # Remove build-time tooling so it does not ship in the image
    # (unzip is left in place — the base image's zip package depends on it)
    microdnf remove -y wget && \
    # Clean up
    microdnf clean all && \
    rm -rf /var/cache/yum/* && \
    rm -rf /var/lib/rpm/__db* && \
    rm -rf /tmp/*

# Install Cluster Manager and dependencies, and set up volume
WORKDIR /cluster

# Copy pre-built Python dependencies from the builder stage
ENV PYTHONUSERBASE=/cluster/.prefix
COPY --from=pybuild /cluster/.prefix /cluster/.prefix

COPY src/mcm ./mcm
COPY src/main.py .
COPY entrypoint.sh .

VOLUME /snapshots
EXPOSE 6033/tcp
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=10s --timeout=5s --retries=3 --start-period=1m --start-interval=1s \
    CMD ["/cluster/main.py", "--log-level", "WARNING", "healthcheck"]
ENTRYPOINT ["/cluster/entrypoint.sh"]
CMD ["join_or_bootstrap"]
