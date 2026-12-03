# BANKDOIT · bastión SSH (#98)
# Única puerta de administración remota hacia los nodos: SSH solo con
# llaves, firewall (iptables) que acepta SSH solo desde el origen permitido
# y fail2ban que bloquea a quien insiste con usuarios o llaves inválidas.
# Incluye el cliente psql para administrar los nodos por TLS desde aquí.
FROM postgres:16.4
RUN apt-get update \
 && apt-get install -y --no-install-recommends openssh-server fail2ban iptables iproute2 python3-systemd- \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --shell /bin/bash --uid 1000 admin \
 && usermod -p '*' admin \
 && mkdir -p /run/sshd /home/admin/.ssh \
 && chmod 700 /home/admin/.ssh && chown admin:admin /home/admin/.ssh \
 && rm -f /etc/ssh/ssh_host_*
COPY sshd_config /etc/ssh/sshd_config
COPY jail.local /etc/fail2ban/jail.local
COPY entrada.sh /usr/local/bin/entrada.sh
RUN chmod 644 /etc/ssh/sshd_config /etc/fail2ban/jail.local && chmod 755 /usr/local/bin/entrada.sh
EXPOSE 22
ENTRYPOINT ["/usr/local/bin/entrada.sh"]
