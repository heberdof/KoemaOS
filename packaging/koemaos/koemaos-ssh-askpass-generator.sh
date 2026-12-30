#!/bin/sh
# KoemaOS: a generator of the person's systemd (systemd.generator(7)), run as the session begins. It puts
# koemaos-ssh-askpass.conf in the service of the keyring's ssh agent, only where it can work: a mount that fails keeps
# the service from starting (226/NAMESPACE), a «-» before the path or not, and ssh would have no window at all. So
# with gcr's asker somewhere else, or with no user namespaces, the service is left as the package has it.
[ -x /usr/lib/gcr4-ssh-askpass ] && unshare --user --mount true 2> /dev/null || exit 0
mkdir -p "${1:?}/gcr-ssh-agent.service.d" && ln -sf /usr/lib/koemaos/koemaos-ssh-askpass.conf "$1/gcr-ssh-agent.service.d/koemaos.conf"
