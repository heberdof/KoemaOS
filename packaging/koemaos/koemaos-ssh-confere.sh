#!/bin/sh
# Usage: koemaos-ssh-confere [ROOT]
# Is what koemaos-ssh-askpass leans on still so in gcr and in ssh-add? Says what is not, one line each, and never fails: the image is
# built and the update rehearsal goes on. With one of them changed, ssh works as gcr has it, and a saved passphrase
# that is wrong hangs it again.
asker=/usr/lib/gcr4-ssh-askpass
[ -x "$1$asker" ] || echo "koemaos: there is no $asker; a saved ssh passphrase that is wrong is not forgotten"
grep -aqF "$asker" "$1/usr/lib/libgcr-4.so" 2> /dev/null \
    || echo "koemaos: libgcr-4.so no longer calls $asker; a saved ssh passphrase that is wrong is not forgotten"
grep -aqF 'ssh-store:%s' "$1/usr/lib/gcr-ssh-agent" 2> /dev/null \
    || echo "koemaos: gcr-ssh-agent no longer saves as ssh-store:PATH; a saved ssh passphrase that is wrong is not forgotten"
grep -aqF 'Bad passphrase, try again for %s%s: ' "$1/usr/bin/ssh-add" 2> /dev/null \
    || echo "koemaos: ssh-add no longer says 'Bad passphrase, try again for'; a saved ssh passphrase that is wrong is not forgotten"
exit 0
