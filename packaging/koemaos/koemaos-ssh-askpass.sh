#!/bin/sh
# KoemaOS: what ssh-add asks with, for the keyring's ssh agent (koemaos-ssh-askpass.conf puts it there).
# gcr answers every question with the passphrase it has saved, a wrong one too, and ssh-add asks again
# for as long as it is wrong: ssh hangs, no window opens, and a processor is busy until the person logs out. When
# ssh-add says that the passphrase was wrong, the saved one is forgotten; gcr then asks the person.
# shortcut: ssh-add cuts the question at 1023 bytes, so a path of some 990 is not forgotten; needs a cure in gcr
case $1 in
    "Bad passphrase, try again for "*": ")
        key=${1#"Bad passphrase, try again for "}
        # ssh-add reads the passphrase from this same output
        secret-tool clear unique "ssh-store:${key%: }" > /dev/null ;;
esac
exec "$XDG_RUNTIME_DIR/koemaos/gcr4-ssh-askpass" "$@"
