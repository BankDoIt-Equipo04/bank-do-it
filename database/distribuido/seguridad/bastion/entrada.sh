#!/bin/bash
# =====================================================================
# BANKDOIT · arranque del bastión (#98)
#   1. Firewall: todo lo que entra se descarta, salvo SSH desde
#      SSH_PERMITIDO (por omisión, la puerta de enlace de la red de Docker,
#      que es por donde llega el equipo anfitrión).
#   2. Llave pública del administrador -> authorized_keys (con los permisos
#      que exige sshd).
#   3. fail2ban vigila la bitácora de sshd.
#   4. sshd en primer plano, escribiendo en /var/log/auth.log.
# =====================================================================
set -euo pipefail
puerta=$(ip route | awk '/^default/ {print $3; exit}')
permitido="${SSH_PERMITIDO:-$puerta/32}"

iptables -F INPUT
iptables -P INPUT DROP
iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
for origen in $permitido; do
    iptables -A INPUT -p tcp --dport 22 -s "$origen" -m conntrack --ctstate NEW -j ACCEPT
done
# Regla explícita para contar lo descartado (evidencia).
iptables -A INPUT -m comment --comment "bankdoit-descartado" -j DROP
echo "Firewall: SSH solo desde $permitido; todo lo demás se descarta."

# Llave del host propia de este contenedor (no se reutiliza entre bastiones).
[ -f /etc/ssh/ssh_host_ed25519_key ] || ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key

install -o admin -g admin -m 600 /claves/admin.pub /home/admin/.ssh/authorized_keys

touch /var/log/auth.log
fail2ban-client -x start > /dev/null
echo "fail2ban activo (jail sshd)."
# sshd escribe en stderr; cada línea se guarda con fecha en formato syslog
# para que fail2ban pueda contarla.
exec /usr/sbin/sshd -D -e 2> >(while IFS= read -r linea; do
    printf '%s bastion sshd[%s]: %s\n' "$(date '+%b %e %H:%M:%S')" "$$" "$linea"
done >> /var/log/auth.log)
